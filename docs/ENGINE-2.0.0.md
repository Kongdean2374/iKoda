# ChaiMusic 2.0.0 — Neural Spatial Audio Engine (development, not a release)

Base: ChaiMusic 1.1.0 fe4a7a63acecf8d5b2a67b3f93ba2c714bd44990.
One complete delivery only; internal commits and CI are not separate user test releases.
Do not merge main or alter the existing 1.1.0 PR/artifact. Keep existing features,
preferences, bypass, EQ recovery, peak protection and full validation.

## Implemented in this branch
- PerceptualAudioStage: stereo-linked broadband masking reduction, sustained
  upper-band attenuation, independent non-bass transient envelopes, phase-aware
  upper-mid side residual, exact mono fold-down of spatial residual.
- Wired into the existing maximum-mode residual path before loudness matching,
  EQ and output protection; reset on discontinuity or budget downgrade.
- Unit tests for silence, reset, body masking, bass budget, phase gating and
  mono fold-down. Not yet executed in Xcode at time of writing.

## Required before 2.0.0 delivery (not implemented by the initial commits)
- Genuine trained, redistribution-compatible offline neural restoration model:
  document provenance/license, training degradation pairs, independent evaluation,
  model digest and measured inference quality. Cover AAC artifact suppression and
  high-band estimation; do not describe inferred content as recovered master data.
- Model loading/preparation and bounded asynchronous PCM processing outside
  the render callback, explicit deadline and underrun diagnostics, dry fallback,
  discontinuity handling, matched delay and stable background playback.
  Core ML/BNNS and hardware availability are measured, not assumed. No JIT.
- Measured/licensed HRTF or explicitly identified physically modeled binaural
  filters; virtual speakers, controllable early reflections, externalization,
  route-aware headphone-only renderer, mono compatibility, head tracking only
  when supported motion data are available; no Atmos claims. Speaker cross-talk
  cancellation requires a calibrated geometry, not a universal phone effect.
- Refine existing oversampled virtual bass, transient and resonance suppression
  with shared gain budgets; avoid redundant processing. Add UI/preferences and
  diagnostics for actual stages, model usage, spatial state and post-EQ true peak.
- Version/branding to 2.0.0 only with complete integration. Preserve original
  comparison, all 1.1.0 regressions, queue and background behavior. Require
  representative real decoded audio, 44.1/48/96 kHz mono/stereo and varied callback
  sizes, impulse/phase/peak/latency checks, release-mode performance, sustained
  background acceptance, all CI and verified IPA. No disabled assertions or
  placeholder model. Physical listening, power and head tracking remain
  unverified until measured on compatible hardware.
