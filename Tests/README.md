# Murr regression checks

Run `Tests/run.sh` with Xcode 27 selected. The harness compiles the production Swift and C sources and uses temporary archives. It leaves the installed app, its preferences and its archive alone. Seed arguments identify individual generated cases in the Swift Testing output.

Run `Tests/run.sh --benchmark` for the archive grouping benchmark. Run `python3 Tests/verify_invariants.py` with `z3-solver` installed to check the symbolic models and reproduce the counterexamples.

## Performance

The benchmark compares the sidebar's original day-by-day filtering with the production grouping function. Each fixture uses UTC and checks identical day order and session order before measuring the median of five runs. The measured operation groups every section in memory.

| Sessions | Days | Before | After | Speedup |
| ---: | ---: | ---: | ---: | ---: |
| 500 | 30 | 13.487 ms | 0.415 ms | 32.5× |
| 5,000 | 365 | 1,317.791 ms | 3.784 ms | 348.3× |
| 10,000 | 1,000 | 7,552.460 ms | 8.228 ms | 917.9× |

Grouping visits each session once, retains encounter order inside each day and sorts the resulting days newest first. Work changes from O(sessions × days) to expected O(sessions + days × log(days)). These timings exclude querying SQLite, rendering SwiftUI and running speech recognition.

The deleted code was the mixer with no enabled callers, the unlinked Marian bridge and its unused ONNX Runtime header, and unused helpers and state. SenseVoice still ships with the ONNX Runtime library and its notices. The app selects either system or microphone audio. Decoding recognizes both legacy system-mode labels.

## Invariants and evidence

| Behavior | Evidence | Assumptions and limits |
| --- | --- | --- |
| A capture handoff partitions samples at the first timestamp at or after the cutover. A retired generation cannot close a newer generation's stream. Dropped frames cannot advance the watermark. | Integer partition and binary-search proofs, generation and watermark models, generated tests through `AudioRoute`. | Finite frame clocks, ordered sample positions and endpoint membership. Bounded buffers can intentionally drop frames. Core Audio scheduling and real device changes are outside the model. |
| Apple Speech buffers never overlap and preserve gaps in converted timestamp units. | Generated frame counts and offsets through the production timestamp calculation at four sample rates. | Actual device resampling, locale availability and framework result draining need integration coverage. Converting seconds to Core Media time can shift a timestamp by one tick. |
| Quiet system audio wakes the gate, digital silence returns it to idle and the next utterance wakes it again. | Generated PCM at low amplitudes with different buffer sizes. | Speech recognition accuracy and real noise floors require recorded or live audio. |
| Draft recovery retains the latest checkpoint, suppresses covered duplicates, indexes recovered text, and clears recovery status when the original is edited. | SQLite fixtures and four writer processes killed with SIGKILL after storing a draft. | Covers application process loss on the local file system. Power loss and interrupted schema upgrades are outside the fixtures. |
| Moving the caption panel fits the target display and keeps a size that already fits. | Real-arithmetic proof for both axes and generated AppKit rectangles. | Positive display and panel dimensions. Native dragging, window-server restrictions and animation still require UI validation. |
| Unchanged caption tokens keep their reveal timing. Both render layers carry the same text, and reopened captions skip old effects. | Generated mixed-script edits and production caption model transitions. | Actual glyph positions, accessibility motion settings and frame timing need rendering checks. |
| An older settings revision cannot re-enable translation after it was disabled. Submissions made while disabled do not write translations. | Integer revision model and generated calls against the production translation actor. | Translation framework in-flight cancellation and local language model availability need integration coverage. |

The Git fixes for cross-display movement, source handoff, quiet speech and draft recovery are represented here. The earlier native analyzer timing issue, disabled translation and the released caption reveal behavior are also covered. This inventory is limited to identifiable regressions and the invariants exercised above. The solver proves the stated models under their assumptions, while the Swift tests exercise their corresponding implementation paths.
