#![deny(unsafe_op_in_unsafe_fn)]

pub mod application;
pub mod artists;
pub mod cache;
pub mod catalogue_store;
mod device_index;
mod ffi;
pub mod franchise;
pub mod identification;
pub mod library;
pub mod listening;
pub mod lyrics;
pub mod media_bytes;
pub mod media_cursor;
pub mod media_store;
pub mod metadata;
mod music_repository;
mod offline_index;
pub mod search;
pub mod snapshot;
pub mod spectrum;
pub mod telegram;

mod telegram_auth;
mod telegram_library;
mod telegram_requests;
mod telegram_scan;
