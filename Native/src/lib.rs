use oxipng::{Deflater, Options, StripChunks, ZopfliOptions};
use rayon::prelude::*;
use std::{
    ffi::{CString, c_char},
    io::Cursor,
    panic::catch_unwind,
    ptr, slice,
};

#[repr(C)]
pub struct Item {
    input: *const u8,
    length: usize,
    output: *mut u8,
    size: usize,
    error: *mut c_char,
}
// Each slot is exclusively borrowed by one worker. Swift keeps inputs immutable and alive.
unsafe impl Send for Item {}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Settings {
    level: u8,
    strip: u8,
    alpha: u8,
    zopfli: u8,
    verify: u8,
    raw_limit: usize,
}

fn optimize(input: &[u8], s: Settings) -> Result<Vec<u8>, String> {
    if !input.ends_with(b"\0\0\0\0IEND\xaeB\x60\x82") {
        return Err("Missing final IEND or trailing data".into());
    }
    let mut opts = match s.level {
        0..=6 => Options::from_preset(s.level),
        7 => Options::max_compression(),
        _ => return Err("Invalid preset".into()),
    };
    opts.strip = match s.strip {
        0 => StripChunks::None,
        1 => StripChunks::Safe,
        2 => StripChunks::All,
        _ => return Err("Invalid strip mode".into()),
    };
    opts.optimize_alpha = s.alpha != 0;
    opts.force = false;
    opts.fix_errors = false;
    opts.scale_16 = false;
    opts.max_decompressed_size = Some(s.raw_limit);
    if s.zopfli != 0 {
        opts.deflater = Deflater::Zopfli(ZopfliOptions {
            iteration_count: 15.try_into().unwrap(),
            iterations_without_improvement: std::num::NonZeroU64::MAX,
            ..Default::default()
        });
    }
    let out = oxipng::optimize_from_memory(input, &opts).map_err(|e| e.to_string())?;
    // Independent streaming decode, including the unchanged case.
    let mut decoder = png::Decoder::new(Cursor::new(&out));
    decoder.set_limits(png::Limits { bytes: s.raw_limit });
    decoder.ignore_checksums(false);
    let mut reader = decoder.read_info().map_err(|e| e.to_string())?;
    while reader.next_row().map_err(|e| e.to_string())?.is_some() {}
    reader.finish().map_err(|e| e.to_string())?;
    Ok(out)
}

/// # Safety
/// Caller owns count distinct initialized slots and valid immutable input slices.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oxi_batch(items: *mut Item, count: usize, s: Settings) -> i32 {
    if items.is_null() || count > 1024 {
        return -1;
    }
    let slots = unsafe { slice::from_raw_parts_mut(items, count) };
    let result = catch_unwind(std::panic::AssertUnwindSafe(|| {
        slots.par_iter_mut().for_each(|item| {
            let result = catch_unwind(|| {
                if item.input.is_null() || item.length == 0 {
                    return Err("Empty PNG".into());
                }
                optimize(unsafe { slice::from_raw_parts(item.input, item.length) }, s)
            })
            .unwrap_or_else(|_| Err("oxipng panicked".into()));
            match result {
                Ok(out) => {
                    item.size = out.len();
                    item.output = Box::into_raw(out.into_boxed_slice()) as *mut u8;
                }
                Err(error) => {
                    item.error = CString::new(error.replace('\0', "?")).unwrap().into_raw()
                }
            }
        });
    }));
    if result.is_ok() { 0 } else { -1 }
}

/// # Safety
/// Item must have been initialized by the caller and filled by oxi_batch.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oxi_release(slot: *mut Item) {
    if let Some(item) = unsafe { slot.as_mut() } {
        unsafe {
            if !item.output.is_null() {
                drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
                    item.output,
                    item.size,
                )));
            }
            if !item.error.is_null() {
                drop(CString::from_raw(item.error));
            }
        }
        item.output = ptr::null_mut();
        item.error = ptr::null_mut();
        item.size = 0;
    }
}
