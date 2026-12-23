//! Cutting the lip and face crops out of a camera frame, ported from Speechless
//! `Engine/flcrops.py` and `Capture.aligned` in `Engine/live.py` (MIT, partly from Ghostwriter,
//! MIT). The arithmetic follows OpenCV 4.10's `estimateAffinePartial2D` with LMEDS,
//! `warpAffine` and `resize` with INTER_AREA, so crops match the reference's.

/// Pixels on each side of a crop.
pub const CROP_SIDE: usize = 96;
/// Pixels on each side of the aligned face the crops are cut from.
const CANVAS: usize = 256;
/// Where the right eye, left eye, nose base and mouth belong on the canvas.
const REFERENCE: [[f32; 2]; 4] = [
    [102.074, 94.272],
    [156.361, 93.578],
    [129.004, 135.903],
    [129.313, 157.823],
];
const MOUTH: usize = 3;
/// The pairs of anchors OpenCV fits, in the order it first draws them.
const PAIRS: [[usize; 2]; 5] = [[0, 1], [0, 3], [1, 2], [2, 3], [0, 2]];

/// The right eye, left eye, nose base and mouth in pixels of the frame, `x` and `y` each.
pub type Anchors = [[f32; 2]; 4];

/// `[a, b, x, c, d, y]`: a point goes to `(a·px + b·py + x, c·px + d·py + y)`.
type Affine = [f64; 6];

/// An 8-bit grayscale image without padding between rows.
#[derive(Clone, Debug)]
pub struct Image {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u8>,
}

/// What the model sees of one frame, each `CROP_SIDE × CROP_SIDE`.
#[derive(Clone, Debug, PartialEq)]
pub struct Crop {
    pub lip: Vec<u8>,
    pub face: Vec<u8>,
}

/// The mean of the window's anchors, moved so that its centre is that of `own`. This keeps
/// the head's position but smooths its shape. In FP32, as the reference computes it: a rounding
/// difference can move the crop's pixels by 1/32.
pub fn smooth<'a>(window: impl IntoIterator<Item = &'a Anchors>, own: &Anchors) -> Anchors {
    let mut sum = [[0f32; 2]; 4];
    let mut count = 0.0;
    for anchors in window {
        count += 1.0;
        for (sum, point) in sum.iter_mut().zip(anchors) {
            sum[0] += point[0];
            sum[1] += point[1];
        }
    }
    let mean = sum.map(|point| point.map(|value| value / count));
    let centre = |set: &Anchors| [0, 1].map(|axis| set.iter().map(|p| p[axis]).sum::<f32>() / 4.0);
    let (from, to) = (centre(&mean), centre(own));
    mean.map(|[x, y]| [x + (to[0] - from[0]), y + (to[1] - from[1])])
}

/// The crops of one frame with these anchors.
pub fn crop(image: &Image, anchors: &Anchors) -> Crop {
    let transform = transform(anchors);
    let canvas = warp(image, &transform);
    let half = CROP_SIDE / 2;
    let [x, y] = apply(&transform, anchors[MOUTH]).map(|centre| {
        // A NaN would come out as 0; the clamp keeps the crop on the canvas either way.
        let centre = centre.clamp(half as f64, (CANVAS - half) as f64);
        (centre.round_ties_even() as usize).max(half) - half
    });
    let lip = canvas
        .chunks_exact(CANVAS)
        .skip(y)
        .take(CROP_SIDE)
        .flat_map(|row| &row[x..x + CROP_SIDE])
        .copied()
        .collect();
    Crop {
        lip,
        face: shrink(&canvas),
    }
}

fn apply(m: &Affine, [x, y]: [f32; 2]) -> [f64; 2] {
    let (x, y) = (f64::from(x), f64::from(y));
    [m[0] * x + m[1] * y + m[2], m[3] * x + m[4] * y + m[5]]
}

/// The rotation, uniform scale and shift that brings the anchors closest to `REFERENCE`.
/// OpenCV tries transforms that fit two of the points exactly, keeps the one with the least
/// median error, and refines it on the points that agree with it. Its random sequence is fixed:
/// with four points it always tries the pairs in `PAIRS`, never the left eye with the mouth.
fn transform(anchors: &Anchors) -> Affine {
    let errors = |m: &Affine| -> [f32; 4] {
        std::array::from_fn(|i| {
            let [x, y] = apply(m, anchors[i]);
            let (dx, dy) = (x as f32 - REFERENCE[i][0], y as f32 - REFERENCE[i][1]);
            dx * dx + dy * dy
        })
    };
    let mut best: Option<(f32, [f32; 4])> = None;
    for pair in PAIRS {
        let errors = errors(&fit(anchors, &pair));
        let mut sorted = errors;
        sorted.sort_by(f32::total_cmp);
        let median = sorted[2];
        if median.is_finite() && best.is_none_or(|(least, _)| median < least) {
            best = Some((median, errors));
        }
    }
    let fitted = best.map(|(median, errors)| {
        let sigma = (2.5 * 1.4826 * (1.0 + 5.0 / 2.0) * f64::from(median).sqrt()).max(0.001);
        let limit = (sigma * sigma) as f32;
        let agreeing: Vec<usize> = (0..4).filter(|&i| errors[i] <= limit).collect();
        fit(anchors, &agreeing)
    });
    match fitted {
        Some(m) if m.iter().all(|value| value.is_finite()) => m,
        // Anchors on one spot: centre them without turning or scaling.
        _ => {
            let shift = [0, 1].map(|axis| {
                (0..4)
                    .map(|i| f64::from(REFERENCE[i][axis] - anchors[i][axis]))
                    .sum::<f64>()
                    / 4.0
            });
            [1.0, 0.0, shift[0], 0.0, 1.0, shift[1]]
        }
    }
}

/// The least-squares similarity transform of the named points; exact for two.
fn fit(anchors: &Anchors, points: &[usize]) -> Affine {
    let count = points.len() as f64;
    let centre = |set: &Anchors| {
        [0, 1].map(|axis| points.iter().map(|&i| f64::from(set[i][axis])).sum::<f64>() / count)
    };
    let (from, to) = (centre(anchors), centre(&REFERENCE));
    let (mut along, mut across, mut spread) = (0.0, 0.0, 0.0);
    for &i in points {
        let [x, y] = [0, 1].map(|axis| f64::from(anchors[i][axis]) - from[axis]);
        let [u, v] = [0, 1].map(|axis| f64::from(REFERENCE[i][axis]) - to[axis]);
        along += x * u + y * v;
        across += x * v - y * u;
        spread += x * x + y * y;
    }
    let (a, b) = (along / spread, across / spread);
    [
        a,
        -b,
        to[0] - a * from[0] + b * from[1],
        b,
        a,
        to[1] - b * from[0] - a * from[1],
    ]
}

/// The frame drawn on the canvas through `m`, bilinear, black outside the frame. Positions are
/// rounded to 1/32 pixel, as OpenCV does.
fn warp(image: &Image, m: &Affine) -> Vec<u8> {
    let determinant = m[0] * m[4] - m[1] * m[3];
    let scale = if determinant == 0.0 {
        0.0
    } else {
        1.0 / determinant
    };
    let (a, b, c, d) = (m[4] * scale, -m[1] * scale, -m[3] * scale, m[0] * scale);
    let (x0, y0) = (-a * m[2] - b * m[5], -c * m[2] - d * m[5]);
    let fixed = |value: f64| (value * 1024.0).round_ties_even() as i64;
    let steps: Vec<(i64, i64)> = (0..CANVAS)
        .map(|x| (fixed(a * x as f64), fixed(c * x as f64)))
        .collect();
    let pixel = |x: i64, y: i64| -> i32 {
        match (usize::try_from(x), usize::try_from(y)) {
            (Ok(x), Ok(y)) if x < image.width && y < image.height => {
                i32::from(image.pixels[y * image.width + x])
            }
            _ => 0,
        }
    };
    let mut canvas = Vec::with_capacity(CANVAS * CANVAS);
    for row in 0..CANVAS {
        let start_x = fixed(b * row as f64 + x0).saturating_add(16);
        let start_y = fixed(d * row as f64 + y0).saturating_add(16);
        for &(step_x, step_y) in &steps {
            let x = start_x.saturating_add(step_x) >> 5;
            let y = start_y.saturating_add(step_y) >> 5;
            let (fx, fy) = ((x & 31) as i32, (y & 31) as i32);
            let (x, y) = (x >> 5, y >> 5);
            let top = pixel(x, y) * (32 - fx) + pixel(x + 1, y) * fx;
            let bottom = pixel(x, y + 1) * (32 - fx) + pixel(x + 1, y + 1) * fx;
            canvas.push(((top * (32 - fy) + bottom * fy + 512) >> 10) as u8);
        }
    }
    canvas
}

/// The canvas shrunk to `CROP_SIDE` by averaging the area each pixel covers.
fn shrink(canvas: &[u8]) -> Vec<u8> {
    let scale = CANVAS as f64 / CROP_SIDE as f64;
    // For each target pixel, the source pixels it covers and how much of each.
    let covered: Vec<Vec<(usize, f32)>> = (0..CROP_SIDE)
        .map(|target| {
            let (start, end) = (target as f64 * scale, (target + 1) as f64 * scale);
            (start as usize..CANVAS)
                .map(|source| {
                    let (left, right) = (source as f64, (source + 1) as f64);
                    let share = (right.min(end) - left.max(start)) / scale;
                    (source, share)
                })
                .take_while(|&(_, share)| share > 1e-6)
                .map(|(source, share)| (source, share as f32))
                .collect()
        })
        .collect();
    let rows: Vec<Vec<f32>> = canvas
        .chunks_exact(CANVAS)
        .map(|row| {
            let mean = |cells: &Vec<(usize, f32)>| -> f32 {
                cells
                    .iter()
                    .map(|&(x, share)| f32::from(row[x]) * share)
                    .sum()
            };
            covered.iter().map(mean).collect()
        })
        .collect();
    let mut out = Vec::with_capacity(CROP_SIDE * CROP_SIDE);
    for cells in &covered {
        out.extend((0..CROP_SIDE).map(|x| {
            let mean: f32 = cells.iter().map(|&(y, share)| rows[y][x] * share).sum();
            mean.round_ties_even() as u8
        }));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `REFERENCE` moved into a frame: turned by `angle`, scaled and shifted.
    fn placed(angle: f64, scale: f64, x: f64, y: f64) -> Anchors {
        REFERENCE.map(|[px, py]| {
            let (px, py) = (f64::from(px), f64::from(py));
            let (sin, cos) = angle.sin_cos();
            [
                (scale * (cos * px - sin * py) + x) as f32,
                (scale * (sin * px + cos * py) + y) as f32,
            ]
        })
    }

    fn close(found: [f64; 2], expected: [f32; 2], tolerance: f64) -> bool {
        (0..2).all(|axis| (found[axis] - f64::from(expected[axis])).abs() < tolerance)
    }

    /// A smooth picture, so that a slightly wrong position shows as a slightly wrong value.
    fn picture(width: usize, height: usize) -> Image {
        let pixels = (0..width * height)
            .map(|i| {
                let (x, y) = ((i % width) as f64, (i / width) as f64);
                (127.5 + 60.0 * (x / 23.0).sin() + 60.0 * (y / 31.0).cos()) as u8
            })
            .collect();
        Image {
            width,
            height,
            pixels,
        }
    }

    #[test]
    fn the_transform_brings_a_turned_and_scaled_face_to_the_reference() {
        for (angle, scale) in [(0.0, 1.0), (0.4, 1.7), (-0.6, 0.45)] {
            let anchors = placed(angle, scale, 211.0, 87.0);
            let m = transform(&anchors);
            for (point, expected) in anchors.iter().zip(REFERENCE) {
                assert!(close(apply(&m, *point), expected, 1e-3), "{angle} {scale}");
            }
        }
    }

    #[test]
    fn one_wrong_anchor_does_not_move_the_others() {
        let mut anchors = placed(0.1, 1.2, 40.0, 60.0);
        anchors[2] = [900.0, 10.0];
        let m = transform(&anchors);
        for i in [0, 1, 3] {
            assert!(close(apply(&m, anchors[i]), REFERENCE[i], 1e-3), "{i}");
        }
    }

    /// Real anchors, and the transforms OpenCV gives for them.
    const OPENCV_TRANSFORMS: [(Anchors, Affine); 2] = [
        (
            [
                [565.63, 198.86],
                [638.95, 205.38],
                [598.22, 242.99],
                [591.74, 272.71],
            ],
            [
                0.8313436,
                0.1045196,
                -392.5213104,
                -0.1045196,
                0.8313436,
                -8.2334897,
            ],
        ),
        (
            [
                [607.98, 209.26],
                [678.42, 223.91],
                [634.69, 261.5],
                [626.26, 292.64],
            ],
            [
                0.7864973,
                0.1716516,
                -414.0513144,
                -0.1716516,
                0.7864973,
                35.578988,
            ],
        ),
    ];

    /// Values from OpenCV 4.10.0: `cv2.estimateAffinePartial2D(anchors, REFERENCE, method=cv2.LMEDS)`.
    #[test]
    fn the_transform_is_opencvs() {
        for (anchors, expected) in OPENCV_TRANSFORMS {
            let found = transform(&anchors);
            for (found, expected) in found.iter().zip(expected) {
                assert!((found - expected).abs() < 1e-3, "{found} is not {expected}");
            }
        }
    }

    #[test]
    fn anchors_on_one_spot_only_centre_the_frame() {
        let m = transform(&[[50.0, 70.0]; 4]);
        assert_eq!((m[0], m[1], m[3], m[4]), (1.0, 0.0, 0.0, 1.0));
        assert!((m[2] - (129.188 - 50.0)).abs() < 1e-3, "{m:?}");
    }

    #[test]
    fn an_upright_face_of_reference_size_is_copied() {
        let image = picture(400, 300);
        let anchors = REFERENCE.map(|[x, y]| [x + 50.0, y + 20.0]);
        let crop = crop(&image, &anchors);
        // The mouth, at (129.313, 157.823), is rounded to (129, 158); the lip crop starts 48
        // pixels before it.
        for (x, y) in [(0, 0), (95, 0), (40, 60), (95, 95)] {
            let source = image.pixels[(y + 158 - 48 + 20) * 400 + x + 129 - 48 + 50];
            let found = crop.lip[y * CROP_SIDE + x];
            assert!(found.abs_diff(source) <= 1, "{found} is not {source}");
        }
        // The face crop averages 8/3 pixels each way.
        let (x, y) = (30, 50);
        let source = image.pixels[(((y as f64 + 0.5) * 8.0 / 3.0) as usize + 20) * 400
            + ((x as f64 + 0.5) * 8.0 / 3.0) as usize
            + 50];
        let found = crop.face[y * CROP_SIDE + x];
        assert!(found.abs_diff(source) <= 6, "{found} is not {source}");
    }

    #[test]
    fn outside_the_frame_is_black_and_the_lip_crop_stays_on_the_canvas() {
        let white = Image {
            width: 64,
            height: 64,
            pixels: vec![255; 64 * 64],
        };
        let crop = crop(&white, &REFERENCE.map(|[x, y]| [x + 5000.0, y]));
        assert_eq!(crop.lip, vec![0; CROP_SIDE * CROP_SIDE]);
        assert_eq!(crop.face, vec![0; CROP_SIDE * CROP_SIDE]);
        // The best fit of these anchors puts the mouth off the canvas.
        let far = [[0.0, 0.0], [10.0, 0.0], [5.0, 8.0], [5.0, 400.0]];
        assert_eq!(super::crop(&white, &far).lip.len(), CROP_SIDE * CROP_SIDE);
    }

    #[test]
    fn shrinking_averages_whole_areas() {
        let flat = shrink(&vec![77; CANVAS * CANVAS]);
        assert_eq!(flat, vec![77; CROP_SIDE * CROP_SIDE]);
        // Columns 0, 3, 6, … white: a target pixel covers 8/3 columns.
        let striped: Vec<u8> = (0..CANVAS * CANVAS)
            .map(|i| {
                if (i % CANVAS).is_multiple_of(3) {
                    240
                } else {
                    0
                }
            })
            .collect();
        // [0, 8/3) holds column 0; [8/3, 16/3) holds column 3; [16/3, 8) holds column 6.
        assert_eq!(&shrink(&striped)[..3], &[90, 90, 90]);
    }

    #[test]
    fn smoothing_keeps_the_frames_own_centre() {
        let own = placed(0.0, 1.0, 10.0, 0.0);
        let before = placed(0.0, 1.0, 0.0, 0.0);
        let after = placed(0.0, 1.0, 50.0, 30.0);
        // The same shape everywhere: only the centre differs, and that is the frame's own.
        let smoothed = smooth([&before, &own, &after], &own);
        for (found, expected) in smoothed.iter().zip(own) {
            assert!(close(found.map(f64::from), expected, 1e-3));
        }
        // A mouth that is 3 pixels lower in one of three frames ends up 1 pixel lower in the
        // mean, less the shift of the centre.
        let mut jumped = own;
        jumped[MOUTH][1] += 3.0;
        let smoothed = smooth([&own, &jumped, &own], &own);
        assert!((smoothed[MOUTH][1] - (own[MOUTH][1] + 0.75)).abs() < 1e-3);
        assert!((smoothed[0][1] - (own[0][1] - 0.25)).abs() < 1e-3);
    }
}
