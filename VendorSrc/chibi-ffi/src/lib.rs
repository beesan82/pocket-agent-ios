use std::ffi::{CString, c_char};
use std::mem::size_of;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::{slice, str};

use chibi_core::gguf::{self, Gguf};
use ::chibi_tts::model::{Model as TtsModel, Options};
use ::chibi_yomi::{layer1, layout::LAYER1, model::Model as YomiModel, words::Words};
use serde_json::{Value, json};

const OK: i32 = 0;
const INVALID_INPUT: i32 = 1;
const MODEL_ERROR: i32 = 2;
const UNREADABLE: i32 = 3;
const INFERENCE_ERR: i32 = 4;
const INTERNAL_ERR: i32 = 5;

#[derive(Clone, Copy)]
struct Error(i32, &'static str);

type Result<T> = std::result::Result<T, Error>;
const INVALID: Error = Error(INVALID_INPUT, "Invalid argument");
const UNREADABLE_TEXT: Error = Error(UNREADABLE, "Cannot read sentence");
const INTERNAL: Error = Error(INTERNAL_ERR, "Internal error");

// Keep the allocation in raw ownership while the model borrows it.
struct Backing(*mut [u32]);

impl Drop for Backing {
    fn drop(&mut self) {
        // SAFETY: This guard owns the original Box and drops it exactly once.
        unsafe { drop(Box::from_raw(self.0)) };
    }
}

struct OwnedModel<M> {
    model: M,
    _backing: Backing,
}

impl<M> OwnedModel<M> {
    // SAFETY: load may retain borrowed bytes only in the returned model.
    // Callers must keep that model and its borrowed parts inside this owner.
    unsafe fn new(bytes: &[u8], load: impl FnOnce(&Gguf<'static>) -> Result<M>) -> Result<Self> {
        let words = vec![0u32; bytes.len().div_ceil(4)].into_boxed_slice();
        let backing = Backing(Box::into_raw(words));
        let data = backing.0.cast::<u8>();
        // SAFETY: The aligned allocation covers bytes.len() bytes and is distinct
        // from the input. Once copied it stays immutable at this address. The
        // backing guard also covers construction errors, and the field order
        // drops the model before its allocation.
        let model = unsafe {
            ptr::copy_nonoverlapping(bytes.as_ptr(), data, bytes.len());
            let file = gguf::read(slice::from_raw_parts(data, bytes.len()))
                .map_err(|_| Error(MODEL_ERROR, "Invalid GGUF"))?;
            load(&file)?
        };
        Ok(Self { model, _backing: backing })
    }
}

#[allow(non_camel_case_types)]
pub struct chibi_yomi {
    model: OwnedModel<YomiModel<'static>>,
    words: Words,
}

#[allow(non_camel_case_types)]
pub struct chibi_tts {
    model: OwnedModel<TtsModel<'static>>,
}

// Raw inputs must designate a live allocation covering the indicated length.
unsafe fn input<'a, T>(data: *const T, count: usize) -> Result<&'a [T]> {
    if data.is_null()
        || !data.is_aligned()
        || count == 0
        || count > isize::MAX as usize / size_of::<T>()
    {
        return Err(INVALID);
    }
    Ok(unsafe { slice::from_raw_parts(data, count) })
}

// Each supplied slot is writable and disjoint per the C ABI contract.
unsafe fn clear<T: Default>(slot: *mut T) {
    if !slot.is_null() {
        unsafe { slot.write(T::default()) };
    }
}

unsafe fn ffi(error: *mut *mut c_char, work: impl FnOnce() -> Result<()>) -> i32 {
    unsafe { clear(error) };
    let failure = match catch_unwind(AssertUnwindSafe(work)) {
        Ok(Ok(())) => return OK,
        Ok(Err(failure)) => failure,
        Err(_) => INTERNAL,
    };
    if !error.is_null() {
        // Fixed messages contain no NUL and never include upstream error details.
        if let Ok(message) = CString::new(failure.1) {
            unsafe { error.write(message.into_raw()) };
        }
    }
    failure.0
}

fn json_string(value: Value) -> Result<CString> {
    CString::new(value.to_string()).map_err(|_| INTERNAL)
}

// SAFETY (all exported functions): C callers must follow the pointer, ownership
// and serialization contract documented in chibi_c.h.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_yomi_create(
    gguf: *const u8,
    gguf_len: usize,
    words_tsv: *const u8,
    words_len: usize,
    out: *mut *mut chibi_yomi,
    error: *mut *mut c_char,
) -> i32 {
    unsafe {
        clear(out);
        ffi(error, || {
            if out.is_null() {
                return Err(INVALID);
            }
            let bytes = input(gguf, gguf_len)?;
            let tsv = str::from_utf8(input(words_tsv, words_len)?).map_err(|_| INVALID)?;
            let mut words = Words::default();
            words.load(tsv).map_err(|_| Error(MODEL_ERROR, "Invalid dictionary format"))?;
            let model = OwnedModel::new(bytes, |file| {
                YomiModel::new(file).map_err(|_| Error(MODEL_ERROR, "Cannot load yomi model"))
            })?;
            out.write(Box::into_raw(Box::new(chibi_yomi { model, words })));
            Ok(())
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_yomi_read_layer1(
    handle: *const chibi_yomi,
    text_utf8: *const u8,
    text_len: usize,
    out_json: *mut *mut c_char,
    error: *mut *mut c_char,
) -> i32 {
    unsafe {
        clear(out_json);
        ffi(error, || {
            if out_json.is_null() || handle.is_null() {
                return Err(INVALID);
            }
            if text_len == 0 {
                return Err(UNREADABLE_TEXT);
            }
            let text = str::from_utf8(input(text_utf8, text_len)?).map_err(|_| INVALID)?;
            let handle = &*handle;
            let substituted = handle.words.substitute(text);
            let out = handle.model.model.read(&substituted).map_err(|_| UNREADABLE_TEXT)?;
            let layer = layer1::layer1(&substituted, &out.tokens, &out.long)
                .map_err(|_| UNREADABLE_TEXT)?;
            let value = json_string(json!({
                "layout": LAYER1,
                "symbols": layer.symbols,
                "pitch": layer.pitch,
                "tokens": out.tokens,
            }))?;
            out_json.write(value.into_raw());
            Ok(())
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_tts_create(
    gguf: *const u8,
    gguf_len: usize,
    out: *mut *mut chibi_tts,
    error: *mut *mut c_char,
) -> i32 {
    unsafe {
        clear(out);
        ffi(error, || {
            if out.is_null() {
                return Err(INVALID);
            }
            let model = OwnedModel::new(input(gguf, gguf_len)?, |file| {
                let model = TtsModel::new(file)
                    .map_err(|_| Error(MODEL_ERROR, "Cannot load tts model"))?;
                if model.config.sample_rate != 24_000.0 {
                    return Err(Error(MODEL_ERROR, "Expected a 24 kHz model"));
                }
                Ok(model)
            })?;
            out.write(Box::into_raw(Box::new(chibi_tts { model })));
            Ok(())
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_tts_metadata(
    handle: *const chibi_tts,
    out_json: *mut *mut c_char,
    error: *mut *mut c_char,
) -> i32 {
    unsafe {
        clear(out_json);
        ffi(error, || {
            if out_json.is_null() {
                return Err(INVALID);
            }
            let config = &handle.as_ref().ok_or(INVALID)?.model.model.config;
            let value = json_string(json!({
                "symbols": config.symbols,
                "voices": config.voices,
                "pitch_values": config.pitch_values,
                "max_tokens": config.max_tokens,
                "sample_rate": 24_000,
            }))?;
            out_json.write(value.into_raw());
            Ok(())
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_tts_synthesize(
    handle: *const chibi_tts,
    ids: *const u32,
    ids_len: usize,
    stress: *const u32,
    stress_len: usize,
    voice: u32,
    speed: f32,
    pitch_shift: f32,
    pitch_range: f32,
    seed: u32,
    out_samples: *mut *mut f32,
    out_count: *mut usize,
    error: *mut *mut c_char,
) -> i32 {
    unsafe {
        clear(out_samples);
        clear(out_count);
        ffi(error, || {
            if out_samples.is_null() || out_count.is_null() || handle.is_null()
                || ids_len != stress_len
            {
                return Err(INVALID);
            }
            let model = &(*handle).model.model;
            let config = &model.config;
            let voice = voice as usize;
            if ids_len > config.max_tokens
                || voice >= config.voices.len()
                || !(0.25..=4.0).contains(&speed)
                || !pitch_shift.is_finite()
                || !(0.0..=3.0).contains(&pitch_range)
            {
                return Err(INVALID);
            }
            let ids = input(ids, ids_len)?;
            let stress = input(stress, stress_len)?;
            if ids.iter().any(|&id| id as usize >= config.symbols.len())
                || stress.iter().any(|&mark| mark as usize >= config.pitch_values)
            {
                return Err(INVALID);
            }
            let ids: Vec<usize> = ids.iter().map(|&id| id as usize).collect();
            let stress: Vec<usize> = stress.iter().map(|&mark| mark as usize).collect();
            let options = Options { voice, speed, pitch_shift, pitch_range, seed };
            let output = model.synthesize(&ids, &stress, &options, None, None)
                .map_err(|_| Error(INFERENCE_ERR, "Cannot synthesize utterance"))?;
            let (samples, count) = samples_into_raw(output.audio);
            out_samples.write(samples);
            out_count.write(count);
            Ok(())
        })
    }
}

fn samples_into_raw(audio: Vec<f32>) -> (*mut f32, usize) {
    let samples = audio.into_boxed_slice();
    let count = samples.len();
    (Box::into_raw(samples) as *mut f32, count)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_samples_free(samples: *mut f32, count: usize) {
    if !samples.is_null() {
        unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(samples, count))) };
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_string_free(string: *mut c_char) {
    if !string.is_null() {
        unsafe { drop(CString::from_raw(string)) };
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_yomi_free(handle: *mut chibi_yomi) {
    if !handle.is_null() {
        unsafe { drop(Box::from_raw(handle)) };
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chibi_tts_free(handle: *mut chibi_tts) {
    if !handle.is_null() {
        unsafe { drop(Box::from_raw(handle)) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::MaybeUninit;
    use std::ptr::{dangling_mut, null, null_mut};

    #[test]
    fn null_arguments_clear_available_slots() {
        unsafe {
            let mut json = dangling_mut();
            let mut error = dangling_mut();
            assert_eq!(chibi_tts_metadata(null(), &mut json, &mut error), INVALID_INPUT);
            assert!(json.is_null());
            assert!(!error.is_null());
            chibi_string_free(error);

            let mut count = 42;
            assert_eq!(
                chibi_tts_synthesize(
                    null(), null(), 0, null(), 0, 0, 1., 0., 1., 0,
                    null_mut(), &mut count, null_mut(),
                ),
                INVALID_INPUT,
            );
            assert_eq!(count, 0);

            chibi_yomi_free(null_mut());
            chibi_tts_free(null_mut());
            chibi_string_free(null_mut());
            chibi_samples_free(null_mut(), 0);
        }
    }

    #[test]
    fn empty_sentence_is_unreadable() {
        // Empty input is rejected before the handle is dereferenced.
        let handle = MaybeUninit::<chibi_yomi>::uninit();
        let mut json = dangling_mut();
        let status = unsafe {
            chibi_yomi_read_layer1(handle.as_ptr(), null(), 0, &mut json, null_mut())
        };
        assert_eq!(status, UNREADABLE);
        assert!(json.is_null());
    }

    #[test]
    fn mismatched_lengths_clear_both_audio_slots() {
        // Count mismatch is rejected before the handle is dereferenced.
        let handle = MaybeUninit::<chibi_tts>::uninit();
        let ids = [0, 1];
        let stress = [0];
        let mut samples = dangling_mut();
        let mut count = 42;
        let status = unsafe {
            chibi_tts_synthesize(
                handle.as_ptr(), ids.as_ptr(), ids.len(), stress.as_ptr(), stress.len(),
                0, 1., 0., 1., 0, &mut samples, &mut count, null_mut(),
            )
        };
        assert_eq!(status, INVALID_INPUT);
        assert!(samples.is_null());
        assert_eq!(count, 0);
    }

    #[test]
    fn invalid_dictionary_is_a_model_error() {
        let dictionary = b"bad header";
        let gguf = [0u8; 1];
        let mut handle = dangling_mut();
        let mut error = null_mut();
        let status = unsafe {
            chibi_yomi_create(
                gguf.as_ptr(), gguf.len(), dictionary.as_ptr(), dictionary.len(),
                &mut handle, &mut error,
            )
        };
        assert_eq!(status, MODEL_ERROR);
        assert!(handle.is_null());
        assert!(!error.is_null());
        unsafe { chibi_string_free(error) };
    }

    #[test]
    fn returned_allocations_use_matching_free_functions() {
        let string = json_string(json!(24_000)).ok().unwrap().into_raw();
        let mut audio = Vec::with_capacity(100);
        audio.extend([0.25, -0.5]);
        let (samples, count) = samples_into_raw(audio);
        assert_eq!(count, 2);
        unsafe {
            assert!(slice::from_raw_parts(samples, count) == [0.25, -0.5]);
            chibi_samples_free(samples, count);
            chibi_string_free(string);
        }
    }

    #[test]
    fn invalid_ranges_are_rejected_before_slice_creation() {
        let data = [0u32; 2];
        let aligned = data.as_ptr();
        let unaligned = aligned.cast::<u8>().wrapping_add(1).cast::<u32>();
        unsafe {
            assert!(input(unaligned, 1).is_err());
            assert!(input(aligned, isize::MAX as usize / 4 + 1).is_err());
        }
    }
}
