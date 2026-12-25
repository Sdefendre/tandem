# Nearby spelling runtime, December 25, 2026

Indexing the nearby labels once per correction saved **105 ms of CPU time** on a long synthetic dictation with 96 labels. A short request with five labels saved 0.12 ms. The measurement starts at `NearbySpelling(context)` and ends after `correct(text)`. Tandem calls this synchronously from `DictationPreload.spelled` on the main actor. It excludes speech recognition, AX traversal, model calls and UI updates.

## Index alone

Each row gives the median per call in milliseconds across 12 fresh processes per version. The warm cases follow a first correction that reads the system word list. The optimization reuses each token's normalized key, number groups and compound status. Both exact and fuzzy matches require the same first normalized character. The index lives only for this correction.

| Synthetic case | CPU before | CPU after | CPU ratio | Wall before | Wall after |
|---|---:|---:|---:|---:|---:|
| First correction, 5 labels, name match | 86.40 | 86.94 | 0.99× | 390.38 | 438.42 |
| Warm common phrase, 5 labels | 0.105 | 0.110 | 0.95× | 0.402 | 0.584 |
| Warm 40 characters, 5 labels | 0.253 | 0.136 | 1.86× | 3.09 | 0.157 |
| Warm 170 characters, 24 labels | 2.99 | 0.602 | 4.97× | 4.62 | 0.606 |
| Warm 40 characters, 96 labels | 2.72 | 0.566 | 4.80× | 18.66 | 0.566 |
| Warm 170 characters, 96 labels | 10.03 | 1.16 | 8.64× | 66.63 | 1.97 |
| Warm 1,870 characters, 96 labels | 113.12 | 8.14 | 13.90× | 755.05 | 21.76 |
| Warm 1,400 characters with numbers, 96 labels | 46.08 | 5.09 | 9.06× | 328.67 | 9.21 |
| One 2,000-character word, 5 labels | 0.839 | 0.824 | 1.02× | 0.838 | 0.825 |

Median process peak RSS for this series was 53.58 MiB before and 53.60 MiB after. The common phrase skips the lazy index. The small difference there and in the first name match gives no evidence of a speedup in those cases.

## Reproduce

The host was an Apple M4 Pro with 24 GiB, macOS 27.4 (26D5036l), Apple Swift 6.4.4 and 235,976 lines in `/usr/share/dict/words`. Other jobs heavily contended for CPU. Compare process CPU first. A large wall ratio can include time spent waiting for the scheduler. These measurements do not establish performance on another Mac or end-to-end latency.

From the repo root, use a temporary directory and the same driver for both sources. The runner alternates order within each pair, records full-process peak RSS in bytes and reports ratios of medians. A fresh process resets Swift static initialization while the OS file cache may remain warm. Use the first patch alone for the table above.

```sh
d=$(mktemp -d)
src=Sources/TandemCore/NearbySpelling.swift
git show 1642400dbcbc652af6c834b0c05f92ca502d4196:"$src" > "$d/initial.swift"
cp "$src" "$d/candidates.swift"
for v in initial candidates
do
  swiftc -O -swift-version 6 -j 1 -whole-module-optimization -num-threads 1 -parse-as-library \
    "$d/$v.swift" scripts/spelling/Benchmark.swift -o "$d/$v"
done
python3 scripts/spelling/compare.py "$d/initial" "$d/candidates" "$d/index.csv" \
  first simple small small-long medium dense-short dense-paragraph dense-long digits unbroken
```

### Repeat with less scheduling delay

Repeating the identical 12-pair series when CPU time and elapsed time were closer gave 100.32 → 7.20 ms CPU (13.94×) and 102.59 → 7.19 ms wall (14.26×) on the long 96-label case. The five-label short request went from 0.216 to 0.131 ms wall. Use a new CSV path for each repetition.
