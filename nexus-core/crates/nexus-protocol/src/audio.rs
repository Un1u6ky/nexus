use std::collections::VecDeque;

/// Bounded PCM queue. Overflow drops the oldest samples so playback delay cannot grow.
#[derive(Debug)]
pub struct AudioQueue {
    max_samples: usize,
    start_samples: usize,
    samples: VecDeque<i16>,
    playing: bool,
}

impl AudioQueue {
    pub fn new(rate: u32, max_ms: u32, start_ms: u32) -> Self {
        let samples = |ms: u32| ((rate as u64) * ms as u64 / 1000) as usize;
        Self {
            max_samples: samples(max_ms).max(1),
            start_samples: samples(start_ms).max(1),
            samples: VecDeque::new(),
            playing: false,
        }
    }

    pub fn push(&mut self, pcm: &[i16]) {
        self.samples.extend(pcm);
        while self.samples.len() > self.max_samples {
            self.samples.pop_front();
        }
    }

    pub fn len(&self) -> usize {
        self.samples.len()
    }

    pub fn is_empty(&self) -> bool {
        self.samples.is_empty()
    }

    /// `None` until the start threshold is reached, and again after an underrun.
    pub fn pull(&mut self, count: usize) -> Option<Vec<i16>> {
        if count == 0 {
            return Some(Vec::new());
        }
        if !self.playing {
            if self.samples.len() < self.start_samples {
                return None;
            }
            self.playing = true;
        }
        if self.samples.len() < count {
            self.playing = false;
            return None;
        }
        Some(self.samples.drain(..count).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn overflow_drops_the_oldest_samples() {
        let mut queue = AudioQueue::new(48_000, 200, 60);
        let first = vec![1i16; 100];
        queue.push(&first);
        queue.push(&vec![2i16; queue.max_samples]);
        assert_eq!(queue.len(), queue.max_samples);
        assert!(queue.samples.iter().all(|sample| *sample == 2));
    }

    #[test]
    fn playback_waits_for_the_start_threshold_and_resets_after_underrun() {
        let mut queue = AudioQueue::new(48_000, 200, 60);
        assert!(queue.pull(10).is_none());
        queue.push(&vec![1i16; queue.start_samples - 1]);
        assert!(queue.pull(10).is_none());
        queue.push(&[1]);
        let taken = queue.pull(10).unwrap();
        assert_eq!(taken.len(), 10);
        let rest = queue.len();
        assert!(queue.pull(rest + 1).is_none());
        assert!(!queue.playing);
    }
}
