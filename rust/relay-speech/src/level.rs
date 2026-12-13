//! How loud the reply now playing is, shared with the app so its voice beam
//! follows the real voice.
//!
//! A 16-byte file in the per-user temp folder, mapped into memory: word 0
//! holds the latest buffer's RMS (0...1, as f64 bits), word 1 the
//! `CLOCK_UPTIME_RAW` nanoseconds it was written. The refill callback stores
//! both with plain atomic writes, so it never allocates, locks or calls into
//! the kernel; the app reads them at frame rate and treats an old stamp as
//! silence. The Swift reader is `SpeechOutputLevel`.

use std::ffi::CString;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::support::{monotonic_nanos, per_user_tmp};

const BYTES: usize = 16;

struct Slot(*const AtomicU64);

// SAFETY: the mapping lives for the whole process and is only touched
// through atomics.
unsafe impl Send for Slot {}
unsafe impl Sync for Slot {}

static SLOT: OnceLock<Option<Slot>> = OnceLock::new();

pub fn path() -> String {
    per_user_tmp("relay_speech_level.bin")
}

/// Maps the file. Call it off the audio thread (output creation) so the
/// callback finds it ready; a failure just leaves the beam on its own rhythm.
pub fn prepare() {
    SLOT.get_or_init(map);
}

fn map() -> Option<Slot> {
    let path = CString::new(path()).ok()?;
    // SAFETY: plain file calls on a valid C string; the descriptor is closed
    // once mapped, and the mapping is never unmapped.
    unsafe {
        let fd = libc::open(
            path.as_ptr(),
            libc::O_RDWR | libc::O_CREAT | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            0o600,
        );
        if fd < 0 {
            return None;
        }
        let mut info: libc::stat = std::mem::zeroed();
        let owned = libc::fstat(fd, &mut info) == 0 && info.st_uid == libc::getuid();
        if !owned || libc::ftruncate(fd, BYTES as libc::off_t) != 0 {
            libc::close(fd);
            return None;
        }
        let base = libc::mmap(
            std::ptr::null_mut(),
            BYTES,
            libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_SHARED,
            fd,
            0,
        );
        libc::close(fd);
        if base == libc::MAP_FAILED {
            return None;
        }
        Some(Slot(base.cast()))
    }
}

/// Audio thread: publishes one buffer's loudness. Does nothing until
/// `prepare` has mapped the file.
pub fn publish(samples: &[i16]) {
    let Some(Some(slot)) = SLOT.get() else { return };
    publish_to(slot.0, samples, monotonic_nanos());
}

fn publish_to(words: *const AtomicU64, samples: &[i16], now: u64) {
    if samples.is_empty() {
        return;
    }
    let sum: f64 = samples
        .iter()
        .map(|&sample| {
            let value = f64::from(sample) / 32768.0;
            value * value
        })
        .sum();
    let rms = (sum / samples.len() as f64).sqrt();
    // SAFETY: `words` points at two aligned u64 words that outlive the call.
    unsafe {
        (*words).store(rms.to_bits(), Ordering::Relaxed);
        (*words.add(1)).store(now, Ordering::Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_buffer_publishes_its_rms_and_the_time() {
        let words = [AtomicU64::new(0), AtomicU64::new(0)];
        let samples: Vec<i16> = (0..480)
            .map(|index| if index % 2 == 0 { 16384 } else { -16384 })
            .collect();
        publish_to(words.as_ptr(), &samples, 42);
        let rms = f64::from_bits(words[0].load(Ordering::Relaxed));
        assert!((rms - 0.5).abs() < 1e-9);
        assert_eq!(words[1].load(Ordering::Relaxed), 42);
        publish_to(words.as_ptr(), &[0; 480], 43);
        assert_eq!(f64::from_bits(words[0].load(Ordering::Relaxed)), 0.0);
        assert_eq!(words[1].load(Ordering::Relaxed), 43);
    }

    #[test]
    fn the_file_lives_in_the_per_user_temp_folder() {
        assert!(path().starts_with("/tmp/relay_speech_level-"));
        assert!(path().ends_with(".bin"));
    }
}
