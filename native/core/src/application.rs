//! Portable policy shared by clients. File, audio and network effects stay with the host.

pub const MAX_QUEUE: usize = 250_000;
const DAY_MS: i64 = 86_400_000;

/// Match each saved occurrence at most once. Items added during shuffle
/// follow the restored occurrences in their current relative order.
pub fn restore_queue(current: &[u32], saved: &[u32], output: &mut [u32]) -> bool {
    let count = current.len();
    if current.iter().any(|&id| id == 0 || id as usize > count) || output.len() < count {
        return false;
    }
    const END: u32 = u32::MAX;
    const USED: u32 = u32::MAX - 1;
    let mut heads = vec![END; count + 1];
    let mut next = vec![END; count];
    for (slot, &id) in current.iter().enumerate().rev() {
        let head = &mut heads[id as usize];
        next[slot] = *head;
        *head = slot as u32;
    }
    let mut written = 0;
    for &id in saved {
        if let Some(head) = heads.get_mut(id as usize).filter(|head| **head != END) {
            let slot = *head;
            output[written] = slot;
            written += 1;
            *head = next[slot as usize];
            next[slot as usize] = USED;
        }
    }
    for (slot, link) in next.into_iter().enumerate() {
        if link != USED {
            output[written] = slot as u32;
            written += 1;
        }
    }
    true
}

pub fn room_position(
    position: i64,
    updated: i64,
    server_now: i64,
    duration: i64,
    playing: bool,
) -> i64 {
    let elapsed = if playing {
        server_now.saturating_sub(updated).clamp(0, DAY_MS)
    } else {
        0
    };
    position
        .saturating_add(elapsed)
        .clamp(0, if duration > 0 { duration } else { DAY_MS })
}

/// 0 leaves audio alone, 1 corrects drift, and 2 reopens completed playback.
pub fn room_correction(
    position: i64,
    target: i64,
    remaining_us: i64,
    since_ms: i64,
    flags: u32,
) -> u32 {
    let changed = flags & 1 != 0;
    let buffering = flags & 2 != 0;
    let completed = flags & 4 != 0;
    if !buffering
        && !completed
        && (changed || since_ms >= 2000)
        && position.abs_diff(target) / 1000 > if changed { 180 } else { 650 }
    {
        1
    } else if completed && changed && remaining_us > 500_000 {
        2
    } else {
        0
    }
}

/// Resolve an ordinary record with an unacknowledged local edit. The host
/// validates the page, acknowledges receipts and handles counter records.
pub fn keep_local(local_time: i64, incoming_time: i64, flags: u32) -> bool {
    let seed = flags & 1 != 0;
    let same_device = flags & 2 != 0;
    let remote_deleted = flags & 4 != 0;
    let local_deleted = flags & 8 != 0;
    let device_after_actor = flags & 16 != 0;
    !seed
        && (same_device
            || (!remote_deleted
                && (local_deleted
                    || local_time > incoming_time
                    || (local_time == incoming_time && device_after_actor))))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queue_keeps_duplicate_occurrences_and_new_order() {
        let mut order = [0; 6];
        assert!(restore_queue(
            &[3, 1, 2, 1, 4, 2],
            &[1, 1, 1, 2, 9],
            &mut order
        ));
        assert_eq!(order, [1, 3, 2, 0, 4, 5]);
        assert!(restore_queue(&[], &[1], &mut []));
        assert!(!restore_queue(&[2], &[0], &mut [0]));
    }

    #[test]
    fn room_clock_and_correction_match_boundaries() {
        assert_eq!(room_position(40, 10, 15, 43, true), 43);
        assert_eq!(room_position(40, 10, 15, 0, false), 40);
        assert_eq!(room_correction(180_999, 0, 0, 0, 1), 0);
        assert_eq!(room_correction(181_000, 0, 0, 0, 1), 1);
        assert_eq!(room_correction(651_000, 0, 0, 1999, 0), 0);
        assert_eq!(room_correction(651_000, 0, 0, 2000, 0), 1);
        assert_eq!(room_correction(651_000, 0, 500_000, 2000, 5), 0);
        assert_eq!(room_correction(651_000, 0, 500_001, 2000, 5), 2);
    }

    #[test]
    fn conflict_policy_preserves_legacy_rules() {
        assert!(!keep_local(5, 4, 1 | 2));
        assert!(keep_local(3, 4, 2 | 4));
        assert!(!keep_local(5, 4, 4 | 8));
        assert!(keep_local(3, 4, 8));
        assert!(keep_local(4, 4, 16));
        assert!(!keep_local(4, 4, 0));
    }
}

mod bridge;
mod desktop_mpv;
mod desktop_stream;
mod desktop_telegram;
pub mod service;
