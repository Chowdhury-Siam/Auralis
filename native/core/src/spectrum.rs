//! Hann-window spectrum for the existing Auralis renderer.
use std::{f64::consts::TAU, sync::OnceLock};

pub const SIZE: usize = 1024;
const BINS: usize = SIZE / 2;

struct Tables {
    hann: [f64; SIZE],
    twiddles: [(f64, f64); BINS],
    reversed: [usize; SIZE],
}

static TABLES: OnceLock<Tables> = OnceLock::new();

/// Input can be unsigned 8-bit PCM or IEEE-754 little-endian f32 PCM. The
/// caller supplies one f32 power value per bin, including the DC bin.
pub fn powers(
    bytes: &[u8],
    format: u8,
    rate: u32,
    output_rate: u32,
    gain: f64,
    output: &mut [f32; BINS],
) -> bool {
    if !(8000..=192000).contains(&rate)
        || !(8000..=192000).contains(&output_rate)
        || !(0.0..=1.0).contains(&gain)
    {
        return false;
    }
    let stride = match format {
        0 => 1,
        1 => 4,
        _ => return false,
    };
    let count = bytes.len() / stride;
    if !(128..=4096).contains(&count) || bytes.len() % stride != 0 {
        return false;
    }
    let sample = |index: usize| -> f64 {
        if stride == 1 {
            (bytes[index] as f64 - 128.0) / 128.0
        } else {
            let start = index * 4;
            f32::from_le_bytes(bytes[start..start + 4].try_into().expect("sample size")) as f64
        }
    };
    let step = rate as f64 / output_rate as f64;
    let mut signal = [0.0f32; SIZE];
    let mut sum = 0.0;
    for (index, point) in signal.iter_mut().enumerate() {
        // Match the renderer's float32 waveform and float64 interpolation.
        let source = (count - 1) as f64 - (SIZE - 1 - index) as f64 * step;
        if source >= 0.0 && gain > 0.0 {
            let left = source as usize;
            let mut value = sample(left);
            let mix = source - left as f64;
            if mix != 0.0 && left + 1 < count {
                value += (sample(left + 1) - value) * mix;
            }
            if value.is_finite() {
                *point = (value / gain).clamp(-1.0, 1.0) as f32;
            }
        }
        sum += *point as f64;
    }
    fft(&signal, sum / SIZE as f64, output);
    true
}

fn fft(signal: &[f32; SIZE], mean: f64, output: &mut [f32; BINS]) {
    let table = TABLES.get_or_init(|| Tables {
        hann: std::array::from_fn(|i| 0.5 - 0.5 * (TAU * i as f64 / (SIZE - 1) as f64).cos()),
        twiddles: std::array::from_fn(|i| {
            let (sin, cos) = (-TAU * i as f64 / SIZE as f64).sin_cos();
            (cos, sin)
        }),
        reversed: std::array::from_fn(|i| i.reverse_bits() >> (usize::BITS - 10)),
    });
    let mut real = [0.0; SIZE];
    let mut imaginary = [0.0; SIZE];
    for i in (0..SIZE).step_by(2) {
        let (left, right) = (table.reversed[i], table.reversed[i + 1]);
        let a = (signal[left] as f64 - mean) * table.hann[left];
        let b = (signal[right] as f64 - mean) * table.hann[right];
        real[i] = a + b;
        real[i + 1] = a - b;
    }
    for stage in 2..=10 {
        let size = 1 << stage;
        let half = size / 2;
        let stride = SIZE / size;
        for (real, imaginary) in real
            .chunks_exact_mut(size)
            .zip(imaginary.chunks_exact_mut(size))
        {
            let (real_low, real_high) = real.split_at_mut(half);
            let (imag_low, imag_high) = imaginary.split_at_mut(half);
            for j in 0..half {
                let (cos, sin) = table.twiddles[j * stride];
                let r = real_high[j] * cos - imag_high[j] * sin;
                let v = real_high[j] * sin + imag_high[j] * cos;
                real_high[j] = real_low[j] - r;
                imag_high[j] = imag_low[j] - v;
                real_low[j] += r;
                imag_low[j] += v;
            }
        }
    }
    for (i, bin) in output.iter_mut().enumerate() {
        *bin = (real[i] * real[i] + imaginary[i] * imaginary[i]) as f32;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stationary_dc_and_sine_match_expected_bins() {
        let mut output = [0.0; BINS];
        assert!(powers(&[160; SIZE], 0, 44100, 44100, 1.0, &mut output));
        assert_eq!(output, [0.0; BINS]);
        let samples: Vec<_> = (0..SIZE)
            .flat_map(|i| (0.5 * (TAU * i as f64 * 16.0 / SIZE as f64).sin() as f32).to_le_bytes())
            .collect();
        assert!(powers(&samples, 1, 44100, 44100, 1.0, &mut output));
        assert!((output[16] - 16352.0).abs() < 1.0);
        assert!(output[15] < output[16] * 0.26 && output[17] < output[16] * 0.26);
        assert!(!powers(&samples[..10], 0, 44100, 44100, 1.0, &mut output));
    }
}
