//! What lip calibration keeps on this Mac: the small grey crops of each sentence the user
//! mouthed with its text, the personal adapter, and the scores that decided whether it is used.
//! Only the user can read any of it. See docs/specs/lipread-calibration.md.

use std::ffi::c_void;
use std::fs::{DirBuilder, File, OpenOptions, Permissions};
use std::io::{BufRead, BufReader, ErrorKind, Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::{Value, json};

use crate::Result;
use crate::align::{CROP_SIDE, Crop};
use crate::files::{self, ENCODER};

/// Bytes of the lip crop, and of the face crop.
const SIDE: usize = CROP_SIDE * CROP_SIDE;
const TAKE: &str = ".take";
/// A file being written. It gets its name when it is whole.
const PARTIAL: &str = ".new";
const VERDICT: &str = "calibration.json";
const ADAPTER: &str = "adapter-";

/// `RELAY_LIPREAD_CALIBRATION_DIR`, else the folder the app uses.
pub fn default_calibration_dir() -> PathBuf {
    files::folder("RELAY_LIPREAD_CALIBRATION_DIR", "lip-calibration")
}

/// One sentence as the user mouthed it.
#[derive(Clone, Debug, PartialEq)]
pub struct Take {
    /// The words as the model writes them.
    pub text: String,
    /// It is only ever read to test an adapter, never to train one.
    pub test: bool,
    /// At 25 fps.
    pub crops: Vec<Arc<Crop>>,
}

/// A stored take without its crops.
#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub number: u64,
    pub text: String,
    pub test: bool,
    pub frames: usize,
}

/// How many words each reader got wrong in the test sentences.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Scores {
    pub words: usize,
    pub standard: usize,
    pub personal: usize,
}

impl Scores {
    /// One word can be luck.
    pub fn is_personal_better(&self) -> bool {
        self.personal + 2 <= self.standard
    }
}

/// The calibration folder.
#[derive(Clone)]
pub struct Store(PathBuf);

impl Store {
    pub fn new(folder: PathBuf) -> Self {
        Self(folder)
    }

    /// Every file in the folder that this module made, by name.
    fn names(&self) -> Result<Vec<String>> {
        let entries = match std::fs::read_dir(&self.0) {
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(vec![]),
            entries => entries?,
        };
        let mut names = vec![];
        for entry in entries {
            // Every name given here is ASCII.
            let Ok(name) = entry?.file_name().into_string() else {
                continue;
            };
            let whole = name.strip_suffix(PARTIAL).unwrap_or(&name);
            if whole == VERDICT || whole.starts_with(ADAPTER) || number(whole).is_some() {
                names.push(name);
            }
        }
        names.sort();
        Ok(names)
    }

    fn create(&self) -> Result<()> {
        DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&self.0)?;
        // It may have been there before.
        std::fs::set_permissions(&self.0, Permissions::from_mode(0o700))?;
        Ok(())
    }

    /// Writes a file that is either whole or not there.
    fn write(&self, name: &str, parts: &[&[u8]]) -> Result<()> {
        let partial = self.0.join(format!("{name}{PARTIAL}"));
        let written = (|| {
            let mut file = OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(true)
                .mode(0o600)
                .open(&partial)?;
            for part in parts {
                file.write_all(part)?;
            }
            file.sync_all()?;
            std::fs::rename(&partial, self.0.join(name))
        })();
        if written.is_err() {
            let _ = std::fs::remove_file(&partial);
        }
        Ok(written?)
    }

    /// Keeps a take and returns its number.
    pub fn save(&self, take: &Take) -> Result<u64> {
        self.create()?;
        let numbers = self.names()?;
        let last = numbers.iter().filter_map(|name| number(name)).max();
        let next = last.unwrap_or(0) + 1;
        let header = json!({"text": take.text, "test": take.test, "frames": take.crops.len()});
        let header = format!("{header}\n");
        let mut parts = vec![header.as_bytes()];
        for crop in &take.crops {
            parts.extend([&crop.lip[..], &crop.face[..]]);
        }
        self.write(&format!("{next:06}{TAKE}"), &parts)?;
        Ok(next)
    }

    /// Every whole take, oldest first.
    pub fn entries(&self) -> Result<Vec<Entry>> {
        let names = self.names()?;
        let numbers = names.iter().filter_map(|name| number(name));
        // One that cannot be read is left out: the others are still worth training on.
        Ok(numbers
            .filter_map(|number| Some(self.open(number).ok()?.0))
            .collect())
    }

    /// A take's description, and its file at the first crop.
    fn open(&self, number: u64) -> Result<(Entry, BufReader<File>)> {
        let file = File::open(self.0.join(format!("{number:06}{TAKE}")))?;
        let size = file.metadata()?.len();
        let mut file = BufReader::new(file);
        let mut line = String::new();
        file.by_ref().take(1 << 16).read_line(&mut line)?;
        let header: Value = serde_json::from_str(&line)?;
        let fields = (|| {
            Some(Entry {
                number,
                text: header["text"].as_str()?.to_owned(),
                test: header["test"].as_bool()?,
                frames: usize::try_from(header["frames"].as_u64()?).ok()?,
            })
        })();
        let entry = fields.ok_or("not a take")?;
        let crops = (entry.frames as u64).checked_mul(2 * SIDE as u64);
        if entry.frames == 0 || crops != size.checked_sub(line.len() as u64) {
            return Err("a take is not whole".into());
        }
        Ok((entry, file))
    }

    pub fn load(&self, number: u64) -> Result<Take> {
        let (entry, mut file) = self.open(number)?;
        let mut crops = Vec::with_capacity(entry.frames);
        for _ in 0..entry.frames {
            let mut crop = Crop {
                lip: vec![0; SIDE],
                face: vec![0; SIDE],
            };
            file.read_exact(&mut crop.lip)?;
            file.read_exact(&mut crop.face)?;
            crops.push(Arc::new(crop));
        }
        Ok(Take {
            text: entry.text,
            test: entry.test,
            crops,
        })
    }

    pub fn remove(&self, number: u64) -> Result<()> {
        Ok(std::fs::remove_file(
            self.0.join(format!("{number:06}{TAKE}")),
        )?)
    }

    /// Records the outcome of a test, with the adapter when it is the one to use from now on.
    /// `write_adapter` writes it to the path it is given. The verdict names the adapter, so
    /// until that is in place the one before counts.
    pub fn decide(
        &self,
        scores: Scores,
        encoder: &str,
        write_adapter: impl FnOnce(&Path) -> Result<()>,
    ) -> Result<()> {
        self.create()?;
        let mut verdict = json!({
            "in_use": "standard",
            "words": scores.words,
            "standard_errors": scores.standard,
            "personal_errors": scores.personal,
        });
        let mut kept = None;
        if scores.is_personal_better() {
            // MLX insists on the ending.
            let partial = self.0.join(format!("{ADAPTER}partial.safetensors"));
            // So that it is never readable by others.
            drop(
                OpenOptions::new()
                    .write(true)
                    .create(true)
                    .truncate(true)
                    .mode(0o600)
                    .open(&partial)?,
            );
            write_adapter(&partial)?;
            std::fs::set_permissions(&partial, Permissions::from_mode(0o600))?;
            File::open(&partial)?.sync_all()?;
            let digest = sha256(&partial)?;
            let name = format!("{ADAPTER}{}.safetensors", &digest[..16]);
            std::fs::rename(&partial, self.0.join(&name))?;
            verdict["in_use"] = json!("personal");
            verdict["adapter"] = json!({"file": name, "sha256": digest});
            verdict["encoder_sha256"] = json!(encoder);
            kept = Some(name);
        }
        self.write(VERDICT, &[format!("{verdict}\n").as_bytes()])?;
        for name in self.names()? {
            if name.starts_with(ADAPTER) && Some(&name) != kept.as_ref() {
                std::fs::remove_file(self.0.join(name))?;
            }
        }
        Ok(())
    }

    fn verdict(&self) -> Result<Option<Value>> {
        match std::fs::read(self.0.join(VERDICT)) {
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
            bytes => Ok(Some(serde_json::from_slice(&bytes?)?)),
        }
    }

    /// The scores of the last test, if there was one.
    pub fn scores(&self) -> Result<Option<Scores>> {
        let Some(verdict) = self.verdict()? else {
            return Ok(None);
        };
        let number = |name: &str| Some(verdict[name].as_u64()? as usize);
        let scores = (|| {
            Some(Scores {
                words: number("words")?,
                standard: number("standard_errors")?,
                personal: number("personal_errors")?,
            })
        })();
        Ok(Some(scores.ok_or("calibration.json has no scores")?))
    }

    /// The adapter to read with, or `None` when the standard model is the one in use. Fails when
    /// there should be one but it is damaged or was made for another encoder.
    pub fn adapter(&self, model_dir: &Path) -> Result<Option<PathBuf>> {
        let Some(verdict) = self.verdict()? else {
            return Ok(None);
        };
        if verdict["in_use"] == "standard" {
            return Ok(None);
        }
        let adapter = &verdict["adapter"];
        let name = adapter["file"].as_str().unwrap_or_default();
        if verdict["in_use"] != "personal" || !name.starts_with(ADAPTER) || name.contains('/') {
            return Err("calibration.json is damaged".into());
        }
        let path = self.0.join(name);
        if adapter["sha256"] != sha256(&path)?.as_str() {
            return Err("the personal adapter is damaged".into());
        }
        if verdict["encoder_sha256"] != encoder_digest(model_dir)?.as_str() {
            return Err("the personal adapter was made for another lip-reading model".into());
        }
        Ok(Some(path))
    }

    /// Deletes everything calibration ever kept.
    pub fn delete(&self) -> Result<()> {
        for name in self.names()? {
            std::fs::remove_file(self.0.join(name))?;
        }
        // Finder leaves this in any folder it has shown.
        let _ = std::fs::remove_file(self.0.join(".DS_Store"));
        match std::fs::remove_dir(&self.0) {
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
            // Someone else's file; the folder was given on the command line.
            Err(error) if error.kind() == ErrorKind::DirectoryNotEmpty => Ok(()),
            result => Ok(result?),
        }
    }

    /// Keeps two trainings, or a training and `delete`, from working on the folder at once.
    /// `None` when another process does. It lasts until the file is dropped.
    pub fn claim(&self) -> Result<Option<File>> {
        self.create()?;
        let folder = File::open(&self.0)?;
        Ok(files::lock(&folder, libc::LOCK_EX | libc::LOCK_NB)?.then_some(folder))
    }
}

/// The number in the name of a take.
fn number(name: &str) -> Option<u64> {
    let digits = name.strip_suffix(TAKE)?;
    let plain = digits.len() >= 6 && digits.bytes().all(|byte| byte.is_ascii_digit());
    plain.then(|| digits.parse().ok())?
}

pub fn encoder_digest(model_dir: &Path) -> Result<String> {
    sha256(&model_dir.join(ENCODER))
}

/// Of a file, as hexadecimal digits. macOS uses the processor's SHA instructions, so the whole
/// encoder takes under half a second.
fn sha256(path: &Path) -> Result<String> {
    /// `CC_SHA256_CTX`, 104 bytes.
    #[repr(C, align(8))]
    struct Context([u8; 104]);
    unsafe extern "C" {
        fn CC_SHA256_Init(context: *mut Context) -> i32;
        fn CC_SHA256_Update(context: *mut Context, data: *const c_void, length: u32) -> i32;
        fn CC_SHA256_Final(digest: *mut u8, context: *mut Context) -> i32;
    }
    let mut file = File::open(path).map_err(|error| format!("{}: {error}", path.display()))?;
    let mut context = Context([0; 104]);
    let mut digest = [0u8; 32];
    let mut buffer = vec![0u8; 1 << 20];
    // SAFETY: the context is as large as CommonCrypto's and only it writes there; the buffer
    // holds `read` bytes, at most a mebibyte; the digest has the 32 bytes that are written.
    unsafe {
        CC_SHA256_Init(&raw mut context);
        loop {
            let read = file.read(&mut buffer)?;
            if read == 0 {
                break;
            }
            CC_SHA256_Update(&raw mut context, buffer.as_ptr().cast(), read as u32);
        }
        CC_SHA256_Final(digest.as_mut_ptr(), &raw mut context);
    }
    Ok(digest.iter().map(|byte| format!("{byte:02x}")).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A folder for one test, gone afterwards.
    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> Self {
            let name = format!("relay-lipread-calibration-{name}-{}", std::process::id());
            let folder = std::env::temp_dir().join(name);
            let _ = std::fs::remove_dir_all(&folder);
            Self(folder)
        }

        fn store(&self) -> Store {
            Store::new(self.0.join("lip-calibration"))
        }

        /// A model folder with an encoder of these bytes.
        fn model(&self, encoder: &str) -> PathBuf {
            let folder = self.0.join("model");
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join(ENCODER), encoder).unwrap();
            folder
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn take(text: &str, frames: u8) -> Take {
        let crop = |i: u8| Crop {
            lip: vec![i; SIDE],
            face: vec![100 + i; SIDE],
        };
        Take {
            text: text.to_owned(),
            test: frames % 2 == 1,
            crops: (0..frames).map(|i| Arc::new(crop(i))).collect(),
        }
    }

    const BETTER: Scores = Scores {
        words: 60,
        standard: 20,
        personal: 18,
    };

    fn files(store: &Store) -> Vec<String> {
        let entries = std::fs::read_dir(&store.0).unwrap();
        let mut names: Vec<String> = entries
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }

    #[test]
    fn digests_are_sha_256() {
        let folder = Folder::new("digest");
        let model = folder.model("abc");
        let digest = encoder_digest(&model).unwrap();
        assert_eq!(
            digest,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn takes_come_back_whole_and_only_the_user_can_read_them() {
        let folder = Folder::new("takes");
        let store = folder.store();
        assert!(store.entries().unwrap().is_empty());
        let (first, second) = (take("open the file", 3), take("save it", 2));
        assert_eq!(store.save(&first).unwrap(), 1);
        assert_eq!(store.save(&second).unwrap(), 2);
        assert_eq!(store.load(1).unwrap(), first);
        assert_eq!(store.load(2).unwrap(), second);
        let entries = store.entries().unwrap();
        assert_eq!(entries[0].text, "open the file");
        assert_eq!((entries[1].number, entries[1].frames), (2, 2));
        let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&store.0), 0o700);
        assert_eq!(mode(&store.0.join("000001.take")), 0o600);
        store.remove(1).unwrap();
        assert_eq!(store.entries().unwrap().len(), 1);
        // Numbers are not used twice while a later take is there.
        assert_eq!(store.save(&first).unwrap(), 3);
    }

    #[test]
    fn a_take_that_is_not_whole_is_left_out() {
        let folder = Folder::new("partial");
        let store = folder.store();
        store.save(&take("open the file", 3)).unwrap();
        store.save(&take("save it", 2)).unwrap();
        let path = store.0.join("000001.take");
        let bytes = std::fs::read(&path).unwrap();
        for damaged in [&bytes[..bytes.len() - 1], b"", b"{}\n", b"no"] {
            std::fs::write(&path, damaged).unwrap();
            let texts: Vec<String> = store
                .entries()
                .unwrap()
                .into_iter()
                .map(|e| e.text)
                .collect();
            assert_eq!(texts, ["save it"]);
        }
    }

    #[test]
    fn an_adapter_is_used_only_when_it_is_better_by_two_words() {
        let folder = Folder::new("better");
        let (store, model) = (folder.store(), folder.model("encoder"));
        let encoder = encoder_digest(&model).unwrap();
        let decide = |scores: Scores| {
            let write = |path: &Path| Ok(std::fs::write(path, "adapter")?);
            store.decide(scores, &encoder, write).unwrap();
            assert_eq!(store.scores().unwrap(), Some(scores));
            store.adapter(&model).unwrap()
        };
        assert_eq!(store.adapter(&model).unwrap(), None);
        let adapter = decide(BETTER).expect("two words fewer");
        assert_eq!(std::fs::read(&adapter).unwrap(), b"adapter");
        let mode = std::fs::metadata(&adapter).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
        // One word fewer is not enough, and the adapter before is gone too.
        let worse = Scores {
            personal: 19,
            ..BETTER
        };
        assert_eq!(decide(worse), None);
        assert_eq!(files(&store), ["calibration.json"]);
    }

    #[test]
    fn a_damaged_or_foreign_adapter_is_not_used() {
        let folder = Folder::new("damaged");
        let (store, model) = (folder.store(), folder.model("encoder"));
        let encoder = encoder_digest(&model).unwrap();
        let write = |path: &Path| Ok(std::fs::write(path, "adapter")?);
        store.decide(BETTER, &encoder, write).unwrap();
        let path = store.adapter(&model).unwrap().unwrap();
        let refused = || store.adapter(&model).unwrap_err().to_string();

        folder.model("another encoder");
        assert_eq!(
            refused(),
            "the personal adapter was made for another lip-reading model"
        );
        folder.model("encoder");
        std::fs::write(&path, "adaptes").unwrap();
        assert_eq!(refused(), "the personal adapter is damaged");
        std::fs::remove_file(&path).unwrap();
        assert!(refused().ends_with("No such file or directory (os error 2)"));
        for damaged in ["{}", "{\"in_use\":\"personal\"}", "{", ""] {
            std::fs::write(store.0.join(VERDICT), damaged).unwrap();
            refused();
        }
    }

    #[test]
    fn a_failed_write_leaves_the_adapter_before_in_use() {
        let folder = Folder::new("failed");
        let (store, model) = (folder.store(), folder.model("encoder"));
        let encoder = encoder_digest(&model).unwrap();
        let write = |path: &Path| Ok(std::fs::write(path, "adapter")?);
        store.decide(BETTER, &encoder, write).unwrap();
        let before = store.adapter(&model).unwrap();
        let fail = |path: &Path| {
            std::fs::write(path, "half")?;
            Err("the disk is full".into())
        };
        assert!(store.decide(BETTER, &encoder, fail).is_err());
        assert_eq!(store.adapter(&model).unwrap(), before);
        // What was left behind goes with the next one.
        store.decide(BETTER, &encoder, write).unwrap();
        assert_eq!(files(&store).len(), 2);
    }

    #[test]
    fn deleting_leaves_nothing_but_the_files_of_others() {
        let folder = Folder::new("delete");
        let store = folder.store();
        store.delete().unwrap();
        store.save(&take("open the file", 3)).unwrap();
        let write = |path: &Path| Ok(std::fs::write(path, "adapter")?);
        store.decide(BETTER, "encoder", write).unwrap();
        // What a process that was killed may leave.
        for name in [
            "000002.take.new",
            "calibration.json.new",
            "adapter-partial.safetensors",
        ] {
            std::fs::write(store.0.join(name), "half").unwrap();
        }
        store.delete().unwrap();
        assert!(!store.0.exists());
        store.save(&take("open the file", 3)).unwrap();
        std::fs::write(store.0.join("letter.txt"), "mine").unwrap();
        store.delete().unwrap();
        assert_eq!(files(&store), ["letter.txt"]);
    }

    #[test]
    fn one_training_at_a_time() {
        let folder = Folder::new("claim");
        let claim = folder.store().claim().unwrap();
        assert!(claim.is_some());
        assert!(folder.store().claim().unwrap().is_none());
        drop(claim);
        assert!(folder.store().claim().unwrap().is_some());
    }
}
