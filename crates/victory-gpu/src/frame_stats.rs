//! Bounded intervals between successful presents, not GPU execution times.
//! Percentiles use nearest rank; a full window explicitly reports lost samples.

const CAPACITY: usize = 4096;

pub(crate) struct FrameStats {
    samples: Vec<f64>,
    omitted: u64,
}

pub(crate) struct Summary {
    pub count: usize,
    pub omitted: u64,
    pub mean_ms: f64,
    pub median_ms: f64,
    pub p95_ms: f64,
    pub p99_ms: f64,
    pub max_ms: f64,
}

impl FrameStats {
    pub fn new() -> Self {
        Self {
            samples: Vec::with_capacity(CAPACITY),
            omitted: 0,
        }
    }

    pub fn record(&mut self, ms: f64) {
        if !ms.is_finite() || ms < 0.0 || self.samples.len() == CAPACITY {
            self.omitted += 1;
        } else {
            self.samples.push(ms);
        }
    }

    pub fn finish(&mut self) -> Option<Summary> {
        if self.samples.is_empty() {
            return None;
        }
        self.samples.sort_unstable_by(f64::total_cmp);
        let n = self.samples.len();
        let rank = |percent: usize| self.samples[(n * percent).div_ceil(100) - 1];
        let summary = Summary {
            count: n,
            omitted: std::mem::take(&mut self.omitted),
            mean_ms: self.samples.iter().sum::<f64>() / n as f64,
            median_ms: (self.samples[(n - 1) / 2] + self.samples[n / 2]) / 2.0,
            p95_ms: rank(95),
            p99_ms: rank(99),
            max_ms: self.samples[n - 1],
        };
        self.samples.clear();
        Some(summary)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_tail_stalls_and_resets_without_growing() {
        let mut s = FrameStats::new();
        assert!(s.finish().is_none());
        for ms in (1..=100).rev() {
            s.record(f64::from(ms));
        }
        let r = s.finish().unwrap();
        assert_eq!((r.count, r.omitted), (100, 0));
        assert_eq!(
            (r.mean_ms, r.median_ms, r.p95_ms, r.p99_ms, r.max_ms),
            (50.5, 50.5, 95.0, 99.0, 100.0)
        );
        assert!(s.finish().is_none());
        s.record(2000.0);
        let r = s.finish().unwrap();
        assert_eq!((r.count, r.median_ms, r.p99_ms), (1, 2000.0, 2000.0));
    }

    #[test]
    fn invalid_and_overflow_samples_are_explicit() {
        let mut s = FrameStats::new();
        for _ in 0..CAPACITY + 3 {
            s.record(16.0);
        }
        for ms in [f64::NAN, f64::INFINITY, -1.0] {
            s.record(ms);
        }
        let r = s.finish().unwrap();
        assert_eq!((r.count, r.omitted), (CAPACITY, 6));
        assert_eq!(s.samples.capacity(), CAPACITY);
    }
}
