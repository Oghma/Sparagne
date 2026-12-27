//! The generator behind the invariant tests' cases, and the seed example's
//! amounts.

use jiff::civil::Date;
use uuid::Uuid;

/// xorshift64*, seeded once per test: the cases are the same on every run.
pub struct Gen(u64);

impl Gen {
    pub const fn new(seed: u64) -> Self {
        Self((seed << 1) | 1)
    }

    pub fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    /// Uniform in `0..n`.
    pub fn below(&mut self, n: u64) -> u64 {
        assert!(n > 0, "empty range");
        self.next_u64() % n
    }

    /// Uniform in `lo..=hi`.
    pub fn range(&mut self, lo: i64, hi: i64) -> i64 {
        let span = u64::try_from(hi - lo).unwrap() + 1;
        lo + i64::try_from(self.below(span)).unwrap()
    }

    pub fn chance(&mut self, percent: u64) -> bool {
        self.below(100) < percent
    }

    /// Uniform in `0..len`.
    pub fn index(&mut self, len: usize) -> usize {
        usize::try_from(self.below(u64::try_from(len).unwrap())).unwrap()
    }

    pub fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.index(items.len())]
    }

    pub fn uuid(&mut self) -> Uuid {
        Uuid::from_u64_pair(self.next_u64(), self.next_u64())
    }

    pub fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = self.index(i + 1);
            items.swap(i, j);
        }
    }

    /// `from` or up to `days` days after it.
    pub fn date(&mut self, from: Date, days: i64) -> Date {
        from.checked_add(jiff::Span::new().days(self.range(0, days)))
            .unwrap()
    }

    /// `n` parts, each `>= 1`, adding up to `sum` (`sum >= n`).
    pub fn partition(&mut self, sum: i64, n: usize) -> Vec<i64> {
        let mut parts = vec![1; n];
        let mut left = sum - i64::try_from(n).unwrap();
        for part in parts.iter_mut().take(n - 1) {
            let take = self.range(0, left);
            *part += take;
            left -= take;
        }
        *parts.last_mut().unwrap() += left;
        parts
    }
}
