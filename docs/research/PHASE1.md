# Phase 1 research results

Run 2026-12-03 on macOS 27.2.1 (Apple Silicon), 4 research agents. "verified-locally" = actually run on that Mac; "documented" = Apple docs/headers or project sources; "inferred" = reasoning, not checked. Scratch experiments were in a temporary folder and are not kept.

Spec edits that came out of this are applied in `docs/ARCHITECTURE.md`; open items are collected there in §14.

## R1 — On-device speech and summaries

### R1.0 Test machine

*Confidence: verified-locally*

Tests ran on macOS 27.2.1 (build 26B131), Xcode SDK MacOSX.sdk (macOS 27.2), Swift 6.4.2, Apple Silicon. Everything below that says 'verified-locally' was seen on macOS 27, not on 26.x. Which APIs need 26 and which need 27 comes from the SDK @available annotations.

**Evidence.** sw_vers → ProductVersion 27.2.1. swiftinterface flags: -target arm64e-apple-macos27.2

Sources: sw_vers; xcrun --show-sdk-path

### R1.1a Do SpeechAnalyzer / SpeechTranscriber / DictationTranscriber exist, and on which OS

*Confidence: verified-locally*

Yes. Speech.swiftinterface declares SpeechAnalyzer (actor), SpeechTranscriber, DictationTranscriber, SpeechDetector, AssetInventory, AssetInstallationRequest and AnalysisContext, all `@available(anyAppleOS 26, *)`. That means macOS 26.0. The file-input entry points are also 26: SpeechAnalyzer(inputAudioFile:modules:finishAfterFile:), start(inputAudioFile:), analyzeSequence(from:). Several things are 27-only: AnalyzerInputConverter, AssetInputSequenceProvider (feeds an AVAsset/track directly), CaptureInputSequenceProvider, AnalyzerInput(CMReadySampleBuffer), and SpeechAnalyzer.Options(ignoresResourceLimits:). The macOS 26 code path should therefore only use AVAudioFile input or hand-built AnalyzerInput(buffer:) sequences. SFSpeechRecognizer.supportsOnDeviceRecognition is API_AVAILABLE(ios(13)) in the header with no macos tag, but it exists and returns real values on macOS.

**Evidence.** grep of .../Speech.framework/Versions/A/Modules/Speech.swiftmodule/arm64e-apple-macos.swiftinterface: lines 13–520 and 672–742 show the availability annotations quoted above. probe.swift printed `SpeechTranscriber.isAvailable: true`.

Sources: MacOSX.sdk Speech.swiftinterface; <scratch>/R1/probe.swift

### R1.1b Locales: SpeechTranscriber vs DictationTranscriber vs SFSpeechRecognizer

*Confidence: verified-locally*

SpeechTranscriber supports 45 locales, including zh-CN, zh-TW, zh-HK, yue-CN and en-US/GB/AU/CA/IN/IE/NZ/SG/ZA, plus de, es, fr, it, ja-JP, ko-KR, pt and many Indian languages. supportedLocale(equivalentTo:) maps zh-Hans, zh_CN and zh-Hans-CN to zh-CN, so a Settings value of 'zh-Hans' resolves correctly. Note that bare 'en' maps to en-NZ for SpeechTranscriber but to en-US for DictationTranscriber, so always pass a full region. DictationTranscriber supports 54 locales and covers more than SpeechTranscriber: it adds ar-SA, ca, cs, da, el, fi, he, hr, hu, id, ms, nb, nl, pl, ro, ru, sk, sv, th, tr, uk and vi-VN. It lacks most of the Indian locales that SpeechTranscriber has. SFSpeechRecognizer.supportedLocales has 62 entries, but those are server locales. On-device on this Mac: en-US supportsOnDeviceRecognition=true, zh-CN=false (log line 'No Assistant asset for language zh-CN'), because the Dictation language asset for Chinese is not installed. There is no public language-identification API in Speech.framework, although the system has a 16 MB asset named com.apple.speech.asr.language.identification.

**Evidence.** probe output: `SpeechTranscriber.supportedLocales (45): [... "yue-CN", "zh-CN", "zh-HK", "zh-TW"]`, `DictationTranscriber.supportedLocales (54)`, `equivalent(zh-Hans): ST=zh-CN DT=zh-CN`, `equivalent(en): ST=en-NZ DT=en-US`, `SFSpeechRecognizer zh-CN: isAvailable=true supportsOnDevice=false`. /System/Library/AssetsV2/com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition contains assets transcription.en (380M), language.identification (16M) and metadata.

Sources: <scratch>/R1/probe.swift

### R1.1c How locale models are installed, whether the app can trigger it, and how big they are

*Confidence: verified-locally*

Through AssetInventory (macOS 26). Call `AssetInventory.assetInstallationRequest(supporting: [module])`. It returns nil when the model is already installed. Otherwise it returns an AssetInstallationRequest (NSObject, ProgressReporting) whose `downloadAndInstall()` the app can call, and its `progress` can drive a progress bar. The app can trigger the download itself; I saw no permission step. AssetInventory.reserve(locale:) and release(reservedLocale:) exist, with maximumReservedLocales = 5 on this Mac. Error codes .assetLocaleNotAllocated and .tooManyAssetLocalesAllocated cover going over that limit. On this Mac zh-CN, zh-TW and ja-JP were not installed, so the app would get a request. Its progress.totalUnitCount was 0 before the download started, so the size cannot be read in advance. The installed English model (com.apple.speech.asr.transcription.en, which covers every en-* locale) is 380 MB on disk. A zh model is probably of similar size, but that is not measured. Gotcha: `AssetInventory.status(forModules:)` returned `.supported` for SpeechTranscriber en-US even though en-US was in installedLocales, assetInstallationRequest returned nil, and transcription worked. DictationTranscriber en-US correctly reported `.installed`. Use `assetInstallationRequest == nil` (or installedLocales) as the 'ready' test, not status. If you run SpeechAnalyzer without the model, it fails with SFSpeechErrorDomain code 5, 'No available audio format among modules or model not installed'. SFSpeechRecognizer's on-device Chinese model is the Dictation asset, which the user installs in System Settings › Keyboard › Dictation. No public API lets an app trigger that download.

**Evidence.** tx.swift output `== st zh-CN … NEEDS DOWNLOAD; progress total units: 0`. Same for ja-JP and zh-TW. With FORCE=1 and no download: `ERROR: … SFSpeechErrorDomain Code=5 "No available audio format among modules or model not installed"`. `du` of AssetsV2 shows dbc052…asset = com.apple.speech.asr.transcription.en at 380M. I did not call downloadAndInstall (no system-wide installs).

Sources: Speech.swiftinterface AssetInventory / AssetInstallationRequest; <scratch>/R1/tx.swift

### R1.2 Do the on-device APIs need the speech-recognition TCC permission

*Confidence: verified-locally*

From an unbundled command-line binary on macOS 27.2, no. SpeechAnalyzer with SpeechTranscriber and with DictationTranscriber both transcribed files while SFSpeechRecognizer.authorizationStatus() stayed .notDetermined (0), before and after, with no prompt. SFSpeechRecognizer with requiresOnDeviceRecognition=true also transcribed en-US with status .notDetermined. The header still says requestAuthorization needs NSSpeechRecognitionUsageDescription and will crash without it. A signed .app bundle has a different TCC identity than a CLI child of a terminal app, so the bundled-app case is not proven here. The task says to verify it with the Phase 2 app. Recommendation: still ship NSSpeechRecognitionUsageDescription in Info.plist, but do not call requestAuthorization up front. Only call it if a transcription fails with a not-authorized error (kAFAssistantErrorDomain 1700 per header).

**Evidence.** tx.swift prints `auth before: 0` and `auth after: 0` around successful ST/DT runs. sf.swift: `auth: 0 onDevice: true` followed by a correct English transcript. SFSpeechRecognizer.h:105–108 covers requestAuthorization and the Info.plist key.

Sources: <scratch>/R1/tx.swift; <scratch>/R1/sf.swift; SFSpeechRecognizer.h

### R1.3 Length limits: 60-minute file

*Confidence: verified-locally*

SpeechAnalyzer with SpeechTranscriber processed a 60-minute file (16 kHz mono Int16 CAF: 60 spoken markers, each padded with silence to 60 s) in one call, SpeechAnalyzer(inputAudioFile:, finishAfterFile:true). It took 13.7 s wall time with 20 MB peak RSS in our process (the model runs out of process). It returned 88 results, all 60 markers were recognised, and segment start times were within −0.18 s to +1.74 s of the true position. There was no length limit and no chunking was needed. DictationTranscriber (timeIndexedLongDictation-like options) took 40.6 s on the same file. It returned only 21 results of about 2 minutes each, and accuracy was worse (look→log, eight→date). SFSpeechRecognizer on-device ran the whole file without error but took 190 s. Its single isFinal result held only the last utterance (minute 60). The other 59 utterances came only as partial results, about 1,413 callbacks, which must be stitched by detecting resets, and those partials carried no usable timestamps (they read 0.00). The header's 'one-minute limit' refers to server recognition. On-device has no hard cutoff, but it cannot be used for long-form work without chunking. Caveat: the test file was mostly silence, so throughput on dense speech will be lower. Input formats: 22.05 kHz AIFF, 16 kHz Int16 CAF, 48 kHz stereo Float32 CAF and AAC .m4a all worked through the AVAudioFile path with no manual conversion, so the prototype's remote.caf, mic.caf and compressed .m4a files can be fed directly.

**Evidence.** `/usr/bin/time -l ./tx st en-US long60.caf` gave `elapsed 13.72s, 88 results`, 20480000 max RSS, and the python check `missing project numbers: [1]` (minute 1 was transcribed as the word 'one'). Offsets ran from −0.18 to 1.74. sf: `elapsed 190.40s` and FULL contained only 'Checkpoint number 60 …'. sf2: `results=1413 final=1`. DT: `elapsed 40.55s, 21 results`, first result [0.00–128.88]. en.m4a and en48s.caf transcribed identically.

Sources: <scratch>/R1/long_st.txt; <scratch>/R1/long_sf2.txt; <scratch>/R1/long_dt.txt; <scratch>/R1/sf2.swift

### R1.4 Real runs: English and Mandarin clips through each API

*Confidence: verified-locally*

English (`say -v Samantha`, 14.0 s; script: 'Hi Mark, thanks for joining the call. I wanted to go over the quarterly budget before Friday. We are about twelve percent over on travel, so let's cut the conference trip to Denver. Can you send me the revised numbers by Wednesday afternoon?'). SpeechTranscriber: 0.46 s, 5 sentence results, text exact apart from 'Hi, Mark.' and 'twelve percent'→'12%'. DictationTranscriber: 0.51 s, 1 result, exact except a dropped comma. SFSpeechRecognizer on-device: 0.38 s, same text as DictationTranscriber. Mandarin (`say -v Tingting`, 14.7 s): blocked on all three engines, and not by TCC. SpeechTranscriber and DictationTranscriber zh-CN need a model download (AssetInventory returned an installation request). Under the task rules I did not download it. SFSpeechRecognizer zh-CN has supportsOnDeviceRecognition=false and fails with kLSRErrorDomain 102 'Failed to access assets'. The Mandarin accuracy comparison is therefore still open.

**Evidence.** tx/sf outputs quoted above. zh: `NEEDS DOWNLOAD`. sf zh-CN: `ERROR: kLSRErrorDomain 102 Failed to access assets`.

Sources: <scratch>/R1/en.txt; <scratch>/R1/zh.txt; <scratch>/R1/tx.swift; <scratch>/R1/sf.swift

### R1.5 Timestamps for interleaving two tracks

*Confidence: verified-locally*

Yes, both new modules give them. Each result has `range: CMTimeRange` (segment level, measured from file start), and with attributeOptions [.audioTimeRange, .transcriptionConfidence] every run of `result.text` (an AttributedString) carries `audioTimeRange` and `transcriptionConfidence` (Double) per word. SpeechTranscriber results are sentence-sized, from about 0.8 s to 13 s, which is the right granularity for transcript.md lines. DictationTranscriber results can span about 2 minutes, so lines would have to be split on run timestamps. SpeechTranscriber run text has a leading space, and it emitted one empty result ([141.72–142.26]). The merger should trim text and drop empty results. SFSpeechRecognizer gives SFTranscriptionSegment.timestamp/duration only on the final result. On long files that covers only the last utterance (see R1.3), so the legacy engine needs per-chunk requests with offsets added.

**Evidence.** tx output, for example `[5.64–10.62]  We are about 12% over on travel, …` with runs `We@5.64+0.30(0.99) are@5.94+0.18(1.00) …`. DT runs `Hi @0.00+0.24(0.87) Mark@0.24+0.51(0.96)`. sf segs `Hi@0.00+0.24`.

Sources: <scratch>/R1/tx.swift

### R1.6 Foundation Models for §5.7 summaries

*Confidence: verified-locally*

The availability API is `SystemLanguageModel.default.availability`, which returns `.available` or `.unavailable(.deviceNotEligible | .appleIntelligenceNotEnabled | .modelNotReady)`. `isAvailable` also exists, and it is all macOS 26.0. The context window is `contextSize`: on macOS 27 it returned 8192. The SDK back-deploys this property and hard-codes `return 4096` before macOS 27, so the window is 4096 tokens on macOS 26.x. `tokenCount(for:)` (prompt, instructions, schema, transcript) is available from macOS 26.4, so chunking should measure tokens there and on 26.0–26.3 fall back to a character estimate. Measured density for Chinese is about 0.54 tokens per character (14,400 chars → 7,801 tokens). A 7,801-token Chinese prompt was accepted under the 8192 window. Exceeding the window raises LanguageModelError.contextSizeExceeded (with contextSize and tokenCount fields). Languages: supportedLanguages includes zh-Hans-CN, zh-Hant-TW, zh-Hant-HK and en-US, and supportsLocale(zh-CN)=true. Guided generation: the @Generable / @Guide macros are in the SDK, and `session.respond(to:generating:)` filled a `CallSummary {title, bullets, actionItems}` struct correctly for a Chinese transcript in 1.4 s (title '课程安排会议准备', action items in Chinese) and for an English one in 1.0 s. macOS 27 also adds PrivateCloudComputeLanguageModel, which is off-device and should not be used given the on-device promise.

**Evidence.** fm.swift output: `availability: available contextSize: 8192`, `tokens zh transcript: 118`, `--- zh (1.4s) title: 课程安排会议准备 … actions: ["带上上次会议记录", "将预算表发送至邮箱", "今晚将文件发送给王老师"]`, `tokens big: 7801` with no error. FoundationModels.swiftinterface lines 446–465 show the contextSize back-deploy with `return 4096`, lines 366–369 the UnavailableReason cases, and lines 405–436 tokenCount @available macOS 26.4.

Sources: <scratch>/R1/fm.swift; MacOSX.sdk FoundationModels.swiftinterface

### R1.7 Automatic language detection

*Confidence: inferred*

Speech.framework has no public on-device spoken-language-ID API on macOS 26 or 27. A system LID asset exists but is not exposed. Workable options are: (a) a per-session locale from Settings, as the spec already says; or (b) a cheap post-hoc check that runs NLLanguageRecognizer on the first SpeechTranscriber result and re-runs with the other locale if the text looks wrong. Option (b) is my suggestion and was not tested.

**Evidence.** No language-identification type exists in Speech.swiftinterface. AssetsV2 has com.apple.speech.asr.language.identification (16M).

Sources: Speech.swiftinterface

### Proposed spec changes

- §2 Platform floor table: change the 'Transcription, fallback (SFSpeechRecognizer, on-device)' row to 'macOS 14.2; only for languages whose Dictation asset the user has installed (en-US is usually present; zh-CN was not on the test Mac and the app cannot download it)'. Add a note under the table that SpeechAnalyzer covers zh-CN, zh-TW, zh-HK, yue-CN and en-* via an app-triggered AssetInventory download (en model 380 MB on disk). Reason: SFSpeechRecognizer zh-CN reported supportsOnDeviceRecognition=false and failed with kLSRErrorDomain 102.
- §2: change 'Summary (Foundation Models) | macOS 26 + Apple Intelligence enabled' to add 'context 4096 tokens on 26.x, 8192 on 27+; tokenCount(for:) from 26.4'. Reason: the SDK back-deploy returns a hard-coded 4096 before macOS 27, and 27.2 returned 8192.
- §5.6: specify that AppleSpeechTranscriber uses SpeechTranscriber (not DictationTranscriber) with attributeOptions [.audioTimeRange, .transcriptionConfidence], fed by `SpeechAnalyzer(inputAudioFile:modules:finishAfterFile:true)` on the whole file with no chunking. Reason: a 60-minute file took 13.7 s with sentence-sized results and timestamps within 2 s. DictationTranscriber took 3× as long, returned ~2-minute results and was less accurate.
- §5.6: add a third engine `AppleDictationTranscriber` (DictationTranscriber) used only when the locale is in DictationTranscriber.supportedLocales but not SpeechTranscriber.supportedLocales (ar, ru, nl, pl, th, vi, tr, uk, …). Its Segments are built by splitting results on run-level audioTimeRange at sentence punctuation.
- §5.6 Transcriber.availability: define `.ready` as `await AssetInventory.assetInstallationRequest(supporting:[module]) == nil`, `.needsDownload(progress)` as non-nil (the app calls downloadAndInstall() and shows request.progress), and `.unsupported` as `supportedLocale(equivalentTo:) == nil`. Note: do NOT use AssetInventory.status(forModules:) as the ready test; it returned .supported for an installed en-US SpeechTranscriber. Also note that AssetInventory allows max 5 reserved locales (tooManyAssetLocalesAllocated).
- §5.6 locale: always resolve the Settings locale with `SpeechTranscriber.supportedLocale(equivalentTo:)` and store a full region tag. Reason: 'zh-Hans' maps correctly to zh-CN, but bare 'en' maps to en-NZ.
- §5.6 LegacySpeechTranscriber: replace 'chunked if it has a length limit' with 'always chunked into ≤55 s pieces split at silence (one SFSpeechURLRecognitionRequest per chunk, requiresOnDeviceRecognition=true, addsPunctuation=true, timestamps offset by chunk start)'. Reason: on a 60-minute file a single request returned only the last utterance as final, its partials had no timestamps, and it took 190 s versus 13.7 s.
- §5.6 TranscriptMerger: add 'trim whitespace and drop empty segments before merging'. Reason: SpeechTranscriber run text has a leading space and it emitted an empty [141.72–142.26] result.
- §5.6: add that macOS 26 code must use only AVAudioFile input or AnalyzerInput(buffer:). AssetInputSequenceProvider, AnalyzerInputConverter and Options(ignoresResourceLimits:) are macOS 27-only. Feeding remote.caf, mic.caf or .m4a directly works (48 kHz stereo Float32 CAF and AAC m4a were verified).
- §5.6: replace 'auto-detect only if research shows an on-device way to do it' with 'no public on-device spoken-language ID exists in Speech (macOS 26/27); v1 uses the Settings/per-session locale only'.
- §5.7: replace 'Long transcripts are chunked to the model's context' with 'Chunk by `SystemLanguageModel.default.contextSize` (4096 on 26.x, 8192 on 27+) minus instructions, schema and output reserve (~1500 tokens). Measure with tokenCount(for:) on 26.4+; on 26.0–26.3 estimate 0.6 tokens/char for CJK and 1.4 tokens/word for English. Catch LanguageModelError.contextSizeExceeded and re-split.' Also add 'availability maps UnavailableReason .deviceNotEligible / .appleIntelligenceNotEnabled / .modelNotReady to user-facing notes; check supportsLocale(locale) and fall back to English instructions if false'.
- §5.7: add 'Use SystemLanguageModel (on-device) only; never PrivateCloudComputeLanguageModel (macOS 27, off-device)'. Reason: the on-device privacy promise in §11.
- §11 Privacy / Info.plist: include NSSpeechRecognitionUsageDescription but do not call SFSpeechRecognizer.requestAuthorization at onboarding. Call it only if a transcription fails with not-authorized (kAFAssistantErrorDomain 1700). Reason: on-device SpeechAnalyzer and SFSpeechRecognizer both ran with authorizationStatus .notDetermined (CLI test); confirm with the bundled app.

### Open items

- Mandarin accuracy (SpeechTranscriber zh-CN vs DictationTranscriber zh-CN) was not measured: the zh-CN model is not installed on this Mac, and downloading it would be a system-wide asset install, which the research rules forbid. A human should allow the download once (AssetInventory.assetInstallationRequest(...).downloadAndInstall()) and then re-run <scratch>/R1/tx st zh-CN zh.aiff and tx dt zh-CN zh.aiff, comparing against zh.txt.
- Download size of the zh-CN SpeechTranscriber model: progress.totalUnitCount is 0 before the download starts. Measure it during the first real download (installed en model = 380 MB on disk).
- TCC for a signed .app bundle: the 'no speech permission needed' result comes from an unbundled CLI binary. Verify in Phase 2 with the self-signed calltap.app that SpeechAnalyzer and SFSpeechRecognizer on-device run with authorizationStatus .notDetermined and no prompt.
- Behaviour on macOS 26.0–26.3 itself (4096 context, no tokenCount, AssetInventory/status quirks) was inferred from SDK annotations. Nothing was run on a 26.x machine.
- Accuracy on a real call recording (narrowband, overlapping speech, noise) was not tested. Only synthetic `say` audio was used, per the privacy rule. The author should compare with their own recording.
- Whether SpeechTranscriber.status(forModules:) returning .supported for an installed locale is a bug or depends on options: worked around by using assetInstallationRequest == nil; may be worth a Feedback.

## R2 + R3 — Core Audio edge cases and browser meetings

### R2.1 Which Info.plist key does the system-audio (process tap) permission use?

*Confidence: verified-locally*

NSAudioCaptureUsageDescription. The TCC service behind it is kTCCServiceAudioCapture. The prompt reads: "%@ would like access to record your system audio." Xcode's key dropdown does not list it, so it has to be typed by hand.

**Evidence.** `strings /System/Library/PrivateFrameworks/TCC.framework/Support/tccd` contains kTCCServiceAudioCapture and NSAudioCaptureUsageDescription next to each other. TCC Localizable.loctable key REQUEST_ACCESS_SERVICE_kTCCServiceAudioCapture = "“%@” would like access to record your system audio." Apple's sample article (doc JSON) says: "you need to include the NSAudioCaptureUsageDescription key in your Info.plist".

Sources: /System/Library/PrivateFrameworks/TCC.framework/Support/tccd; https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps; https://github.com/insidegui/AudioCap

### R2.1 When is the prompt shown, and can we query or request it ahead of time?

*Confidence: documented*

The prompt appears the first time the app starts IO on an aggregate device that contains a tap (AudioDeviceStart). Creating the tap or the aggregate device does not show it. There is no public API to check or request this permission: nothing in CoreAudio, AVFAudio or ScreenCaptureKit headers mentions it. AudioCap checks and requests it through private TCC SPI, and we are not using that. The public-API way to request is to run a short self-test during onboarding: create a private, muted tap on calltap's own process (kAudioHardwarePropertyTranslatePIDToProcessObject), play a quiet tone through it for about 0.5 s, and start the aggregate device. That start shows the prompt at a moment the user expects. Then: any non-zero sample means granted; all zeros means denied or not yet decided. (This self-test is a design; I did not run it, see open items.) On this Mac, AudioHardwareCreateProcessTap returned noErr for six descriptions with no prompt, which matches Apple's statement that the prompt comes at start.

**Evidence.** Apple doc JSON: "The first time you start recording from an aggregate device that contains a tap, the system prompts you to grant the app system audio recording permission." An Apple engineer said the same on forums thread 771864. A grep of the SDK headers for AudioCapture, TCC and authoriz in CoreAudio, AVFAudio and ScreenCaptureKit found only unrelated SCStreamError audio codes. Local probe.swift created and destroyed taps (create=0) without calling AudioDeviceStart, and none of the calls blocked.

Sources: https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps; https://developer.apple.com/forums/thread/771864; https://github.com/insidegui/AudioCap

### R2.1 What happens on denial?

*Confidence: documented*

Every call returns noErr and the IO proc keeps firing, but the buffers are all zeros. The app gets no error and no notification. A revoked grant looks the same. Separately, a forum report on 26.5 beta describes an all-zero tap in the middle of a session while the target was audible, fixed only by a full rebuild (stop, destroy IO proc, destroy aggregate, destroy tap, recreate). So exact digital silence while the target reports IsRunningOutput=1 is ambiguous: it means either no permission or a stuck tap.

**Evidence.** Developer reports on forums threads 771864 and 825780 and dev.to "2000 buffers of nothing". One Reddit report instead says creation fails with kAudioHardwareIllegalOperationError. That conflicts with the others and is unconfirmed. I did not test denial locally, because a real start would trigger TCC for the agent's responsible process.

Sources: https://developer.apple.com/forums/thread/771864; https://developer.apple.com/forums/thread/825780; https://dev.to/nickdelv/2000-buffers-of-nothing-3i8

### R2.1 Differences across 14.2 / 14.4 / 15 / 26 / 27

*Confidence: verified-locally*

AudioHardwareCreateProcessTap and AudioHardwareDestroyProcessTap are API_AVAILABLE(macos(14.2)). macOS 26 adds CATapDescription.bundleIDs and .processRestoreEnabled (the tap keeps the process by bundle ID across its restarts). On macOS 27, a fresh CATapDescription(stereoMixdownOfProcesses:) defaults to isPrivate=true, processRestoreEnabled=true, muteBehavior=unmuted, mixdown=true. Older OSes may have different defaults, so set every field explicitly. Apple's sample and AudioCap state 14.4 as their minimum ("With macOS 14.4, Apple introduced new API in CoreAudio"). Whether the TCC prompt and process-object properties behave correctly on 14.2–14.3 is unverified. From 15 on, users manage the grant under System Settings > Privacy > Screen & System Audio Recording ("System Audio Recording Only"). macOS 27 adds only kAudioDevicePropertySuggestedReferenceDevice (an echo-cancellation reference for VAD), which does not affect calltap.

**Evidence.** SDK headers: AudioHardwareTapping.h:44,54 (14.2); CATapDescription.h:135-136 and 166-167 (macos 26.0); AudioHardware.h:1031 (macos 27.0). Local dflt.swift printed "default restore=true private=true mute=0 exclusive=false mixdown=true". The read-back after setting restore=false showed false.

Sources: MacOSX.sdk CoreAudio.framework/Headers/CATapDescription.h; MacOSX.sdk CoreAudio.framework/Headers/AudioHardwareTapping.h; https://raw.githubusercontent.com/insidegui/AudioCap/main/README.md

### R2.2 Chrome (and Chromium browsers): which process owns audio output and mic?

*Confidence: verified-locally*

Output comes from the Chrome helper running `--type=utility --utility-sub-type=audio.mojom.AudioService`. Its bundle ID is com.google.Chrome.helper, it has no NSRunningApplication name, and its parent PID is the main browser. The main com.google.Chrome process has an audio object but never outputs. Renderers have no audio objects at all. A second helper (video_capture.mojom.VideoCaptureService) also has an audio object. Several Chrome instances share the same helper bundle ID, so attribution has to go by parent PID. Mic input in Chromium on macOS also runs in the AudioService. I did not see this happen here (no tab was using the mic). Edge, Arc and Brave use the same Chromium structure, with helper IDs com.microsoft.edgemac.helper, company.thebrowser.browser.helper and com.brave.Browser.helper. Those browsers are not installed here, so this part is inferred.

**Evidence.** `calltap list`: 65865 com.google.Chrome; 65962 com.google.Chrome.helper; 77599 com.google.Chrome.helper (Google Chrome Helper (Aperitif)). ps showed 65962 = --utility-sub-type=audio.mojom.AudioService and 77599 = video_capture.mojom.VideoCaptureService, both with ppid 65865. I then ran an isolated headless Chrome (temp profile in scratch) playing a WebAudio tone at gain 0.0003. `calltap list` showed `73738 - yes com.google.Chrome.helper`, and 73738 was that instance's AudioService (ppid = headless main 73716). The headless main process had no audio object.

Sources: <scratch>/coreaudio-browser/hc/tone.html; <scratch>/coreaudio-browser/calltap

### R2.2 Safari / WebKit: which process owns audio and mic?

*Confidence: verified-locally*

Safari's audio output and mic capture run in the com.apple.WebKit.GPU XPC service. It is shared code, and each WebKit host app gets its own instance (Mail, WebThumbnailExtension, Safari...). Its ppid is 1 (launchd), so a parent PID does not lead back to Safari. The only public way to attribute an instance is its NSRunningApplication.localizedName, "<Host> Graphics and Media", and that string is probably localized. Important: the prototype's INFRA blacklist in calltap_dash.py:50 contains "webkit.gpu", so Safari meetings can never be detected today.

**Evidence.** `calltap list`: 71576 com.apple.WebKit.GPU (Mail Graphics and Media) and 71600 com.apple.WebKit.GPU (WebThumbnailExtension Graphics and Media), ppid 1. `codesign -d --entitlements` on com.apple.WebKit.GPU.xpc shows com.apple.tcc.delegated-services = [kTCCServiceCamera, kTCCServiceMicrophone], meaning it captures mic on behalf of the host app. Safari was not running, so I could not observe Safari's own GPU process live.

Sources: /System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc; ~/Developer/calltap/calltap_dash.py

### R2.2 Firefox

*Confidence: inferred*

Firefox is not installed, so this is unverified. From Mozilla's AudioIPC/cubeb remoting design, audio output on macOS is remoted to the parent process (org.mozilla.firefox), and getUserMedia capture also runs in the parent. Content processes (org.mozilla.plugincontainer) should not own audio output. This needs to be checked with `calltap list` while a Firefox tab plays audio.

**Evidence.** No local install. Based on my knowledge of Mozilla's architecture, not on a source fetched this session.

### R2.2 Can a tap target helper processes, and does a parent PID or bundle ID cover children?

*Confidence: verified-locally*

Yes, a tap can target helper process objects directly. A tap built from object IDs [main, AudioService helper, VideoCapture helper] was created, and its read-back bundleIDs listed both com.google.Chrome and com.google.Chrome.helper. CATapDescription has no PID-tree or child semantics: it takes AudioObjectIDs only. The macOS 26 bundleIDs property matches exactly. bundleIDs=[com.google.Chrome] resolved to the main process only (object 128) and would record nothing. bundleIDs=[com.google.Chrome.helper] resolved to just one of the two helper objects (129 but not 132). For browsers, then: resolve the targets yourself (the process object whose PID is the browser or whose parent PID is the browser, and which reports IsRunningOutput or IsRunningInput), pass explicit object IDs, and re-resolve when kAudioHardwarePropertyProcessObjectList changes. A non-existent object ID fails creation with '!obj' (560947818). A bundleID that is not running creates an empty tap that would fill in later if restore is on.

**Evidence.** probe.swift output: "by object IDs (chrome+helpers): create=0 ... readback processes=[132, 129, 128] bundleIDs=[com.google.Chrome.helper, com.google.Chrome]"; "bundleIDs=[com.google.Chrome]: readback processes=[128]"; "bundleIDs=[com.google.Chrome.helper] restore: readback processes=[129]"; "bundleIDs=[not running]: create=0 processes=[]"; "bogus object id 999999: create=560947818". No AudioDeviceStart was called, so no audio was captured.

Sources: <scratch>/coreaudio-browser/probe/probe.swift

### R2.3 Continuity: which process outputs a relayed iPhone call?

*Confidence: inferred*

Most likely avconferenced, the same process as FaceTime. callservicesd (com.apple.TelephonyUtilities) controls the relay, and its binary contains CSDRelayController, CSDRelayIDSService and CSDAVConference/CSDAVCSessionDelegate classes. That means the relay audio is an AVConference session, and AVConference sessions run in avconferenced. If so, the existing FaceTime rule (avconferenced mic-in-use, tap avconferenced) already catches Continuity calls at no extra cost. callservicesd has its own audio process object, probably for ringtones and call sounds, and must not start a recording. On macOS 26+, the Phone app (com.apple.mobilephone, /System/Applications/Phone.app) can be used to label the call. No Apple document names the process, and Apple's own guidance says the audio goes over a peer-to-peer link between the devices. Apple's Phone app also has built-in call recording (an audible notice, saved to Notes), which is a sanctioned alternative.

**Evidence.** `strings /System/Library/PrivateFrameworks/TelephonyUtilities.framework/callservicesd` shows CSDRelayController, CSDAVConference, CSDAVCSessionDelegate, CSDRelayIDSDualSession. `calltap list` shows 682 com.apple.TelephonyUtilities (callservicesd) and 897 com.apple.avconferenced as audio objects. Phone.app CFBundleIdentifier = com.apple.mobilephone. I placed no call.

Sources: /System/Library/PrivateFrameworks/TelephonyUtilities.framework/callservicesd; https://support.apple.com/guide/security/sec28a79bf17/web; https://support.apple.com/guide/phoneapp/phn4828a6

### R2.4 Prototype TapRecorder/MicRecorder: obsolete or risky parts

*Confidence: verified-locally*

(a) CATapDescription.isPrivate is never set. The default on macOS 27 is private, but I showed that an explicitly public tap is visible to every other process through kAudioHardwarePropertyTapList, including its name and target process list. Set it to true explicitly, because defaults on 14.x are not guaranteed. (b) kAudioAggregateDeviceTapAutoStartKey=true is documented to make AudioDeviceStart "wait until a tapped process begins receiving its first audio", and it requires the private key, which the prototype sets. That is fine together with AlignedWriter padding. But the stall watchdog then cannot tell "waiting for auto-start" apart from "dead". Keep IsRunningOutput gating, which the prototype already does. (c) kAudioSubTapDriftCompensationKey=true is correct, because the tap clock and the main sub-device clock differ. kAudioSubTapDriftCompensationQualityKey can be set too. (d) The watchdog only catches "no callbacks". It also needs a rule for "target IsRunningOutput but tap peak exactly 0 for N s", answered with a full rebuild, because of the 26.x all-zero report. On the first such event of a session it should also raise a "system audio permission may be off" check. (e) On 26+, use bundleIDs plus processRestoreEnabled for single-process apps (Zoom, WeChat) so app restarts survive without resolve(). For browsers and for avconferenced, explicit object IDs are still needed (see R2.2). (f) The IO block does AVAudioFile.write and AVAudioConverter work on the IO queue. Disk stalls can drop tap data, so move to a lock-free ring buffer drained by a writer queue (inferred risk, not observed). (g) Nothing in the 27 SDK deprecates the prototype's APIs. kAudioDevicePropertySuggestedReferenceDevice (27) is irrelevant. (h) A rebuild on default-output change is still needed, because the aggregate's main sub-device and clock is the old device.

**Evidence.** pubtap.swift with isPrivate=false: another process's taplist printed "tap 48 err=0 name=calltap-public-test private=false". With isPrivate=true, the tap was not listed. The AudioHardware.h:1630-1640 TapAutoStart discussion quotes the wait and private-key requirement. calltap.swift lines for TapRecorder.build show no desc.isPrivate. The forums 825780 all-zero report is cited above.

Sources: ~/Developer/calltap/calltap.swift; <scratch>/coreaudio-browser/probe/pubtap.swift; https://developer.apple.com/forums/thread/825780

### R3 Least-permission way to tell a meeting tab from a video tab

*Confidence: verified-locally*

Recommendation. Primary: per-browser Apple Events (Automation), reading the URL of every tab. Automation is the narrowest grant: one prompt per browser ("calltap wants to control Google Chrome"), shown only when that browser first becomes a mic+output candidate. Preflight it without a prompt using AEDeterminePermissionToAutomateTarget(askUserIfNeeded:false), which returns errAEEventWouldRequireUserConsent (-1744) when undecided and errAEEventNotPermitted (-1743) when denied. It sees all tabs, background ones included, which matters because a meeting tab is often not the active one. It covers Safari (`URL of tabs of windows`), Chrome, Edge, Brave and Arc (Chromium sdef: `URL`/`title` of tabs, `active tab`). Requirements: Info.plist NSAppleEventsUsageDescription plus the hardened-runtime entitlement com.apple.security.automation.apple-events. It does not cover Firefox, which has no tab dictionary (inferred). Fallback: Accessibility, opt-in. AXUIElement windows give AXTitle (active tab title) for every browser including Firefox. Chrome also exposes AXDocument = the active tab's URL on standard windows (verified). Requirement: Accessibility trust (AXIsProcessTrustedWithOptions with prompt). Downsides: it is a global, powerful grant, and it only shows the active tab per window. Not recommended: CGWindowListCopyWindowInfo kCGWindowName. It needs Screen Recording (CGPreflightScreenCaptureAccess / CGRequestScreenCaptureAccess), which also grants pixels, re-prompts monthly on macOS 15+, and shows only front-tab titles, with gating that is undocumented and drifting (a 27-beta report says even kCGWindowOwnerName goes nil without it). Also not recommended: a browser extension plus native messaging, which needs per-store distribution, and Chrome's tabs API has no mic-in-use field anyway. Browsers' own mic indicators are not exposed via any public API. Match rules: meet.google.com/<xxx-xxxx-xxx>, teams.microsoft.com or teams.live.com with /meetup-join or a calling view, *.zoom.us/wc/, app.slack.com huddle (the URL may not change during a huddle, see open items).

**Evidence.** Safari.sdef: class tab has URL, name; window has `current tab`. Chrome scripting.sdef: tab has URL and title; window has `active tab`; NSAppleScriptEnabled=1. AppleEvents.h:336-373 documents AEDeterminePermissionToAutomateTarget (macOS 10.14) and -1743/-1744. CGWindow.h:295-300 covers CGPreflightScreenCaptureAccess. Local ax2.swift over Chrome windows (values not printed): "win7 subrole=AXStandardWindow titleLen=32 doc=http-url", so AXDocument carries the URL. Both CGPreflightScreenCaptureAccess and AXIsProcessTrusted returned true for this agent's responsible process, so I could not show the gating itself here.

Sources: /Applications/Safari.app/Contents/Resources/Safari.sdef; /Applications/Google Chrome.app/Contents/Resources/scripting.sdef; MacOSX.sdk AE.framework/Headers/AppleEvents.h; MacOSX.sdk CoreGraphics.framework/Headers/CGWindow.h; <scratch>/coreaudio-browser/r3/ax2.swift; https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/; https://developer.apple.com/forums/thread/839069

### Proposed spec changes

- §5.2 AudioCapture / TapRecorder: always set `desc.isPrivate = true` and `desc.muteBehavior = .unmuted` explicitly (defaults differ by OS; an explicitly public tap is listed to every process via kAudioHardwarePropertyTapList, verified locally). On macOS 26+, for single-process catalog apps, also set `desc.bundleIDs = [tapTarget]` and `desc.isProcessRestoreEnabled = true` so an app restart does not need a rebuild.
- §5.2 AudioCapture: add a 'zero-stall' rule next to the callback-stall watchdog: if the target reports kAudioProcessPropertyIsRunningOutput=1 while the tap's peak is exactly 0.0 for 5 s, do a full rebuild (stop, destroy IO proc, destroy aggregate, destroy tap, recreate). If the zeros persist after one rebuild, mark the session `remoteSilentPossiblyNoPermission` and surface a menu-bar warning. Reason: denial and the 26.x stuck-tap bug both show up only as digital zeros.
- §5.2 AudioCapture: move AVAudioFile writes and AVAudioConverter work out of the IO block into a ring buffer drained on a writer queue; the IO block only copies samples and the host time.
- §5.3 Detection / AppCatalog: browser entries need `tapTargets` resolved at runtime, not a fixed bundle ID: Chromium (Chrome com.google.Chrome, Edge com.microsoft.edgemac, Arc company.thebrowser.Browser, Brave com.brave.Browser) = every process object whose ppid is the browser's main PID (in practice the `<bundle>.helper` AudioService). Safari = com.apple.WebKit.GPU objects whose NSRunningApplication.localizedName starts with Safari's localizedName. Firefox = the main org.mozilla.firefox process (to verify). Pass explicit AudioObjectIDs, never `bundleIDs` (exact match: com.google.Chrome resolves to the silent main process only, and com.google.Chrome.helper resolved to 1 of 2 helpers). Re-resolve on kAudioHardwarePropertyProcessObjectList changes.
- §6.1 rule 2 (INFRA list ported from calltap_dash.py:50): remove `webkit.gpu` from the infra blacklist and replace it with the Safari attribution above. As ported, the blacklist makes Safari meetings undetectable.
- §6.1 FaceTime entry: note that iPhone calls relayed via Continuity are expected to run in avconferenced as well (callservicesd uses CSDRelay plus CSDAVConference), so they are caught by the existing avconferenced rule. Label them 'Phone' when com.apple.mobilephone is running or frontmost. Add callservicesd to the infra list (it has its own audio object, likely ringtones). Move Continuity from §1 Non-goals to 'expected to work, verify in §10'.
- §6.2 Browser meetings: name the MeetingHint sources. Primary = Apple Events per browser (read the URL of all tabs; Safari, Chrome, Edge, Brave, Arc), requested lazily the first time that browser becomes a mic+output candidate, preflighted with AEDeterminePermissionToAutomateTarget(askUserIfNeeded:false). Fallback (opt-in toggle 'Better browser detection (Accessibility)') = AX window AXTitle, plus AXDocument for Chromium, which also covers Firefox. Do not use CGWindowList kCGWindowName / Screen Recording.
- §9 Info.plist and entitlements: add `NSAppleEventsUsageDescription` and the hardened-runtime entitlement `com.apple.security.automation.apple-events`. Note that `NSAudioCaptureUsageDescription` must be typed by hand (it is not in Xcode's list).
- §8 Onboarding: system-audio permission step = a public-API self-test (private muted tap on calltap's own process object, play a quiet tone for 0.5 s, AudioDeviceStart → shows the prompt; non-zero samples = granted). Re-run it from Settings > 'Check permissions'. State in the UI that macOS offers no way to read this permission, so a revoked grant shows up as silent remote tracks.

### Open items

- Run the system-audio permission self-test (own-process tap plus tone) from a properly signed calltap.app in a user session, and confirm: the prompt fires at AudioDeviceStart, denial gives exact zeros with noErr, and the toggle under System Settings > Screen & System Audio Recording > System Audio Recording Only revokes it the same way. I did not run this, because a real start would trigger TCC for the agent's responsible process.
- Behaviour on 14.2–14.3 versus 14.4: AudioCap and Apple's sample state 14.4 as their minimum. Check in a 14.2 VM whether the TCC prompt exists and whether kAudioProcessPropertyIsRunningInput/Output work there. If not, the 14.2 floor works only nominally.
- Continuity: during a real relayed iPhone call, run `calltap list` and confirm avconferenced (not callservicesd) shows MIC=yes and OUT=yes, and that tapping it yields the remote party.
- Safari live check: during a Meet call in Safari, confirm the 'Safari Graphics and Media' WebKit.GPU process shows both MIC=yes and OUT=yes, and check its localizedName in a zh-Hans locale.
- Firefox, Edge, Arc: none are installed on this Mac. Confirm which process owns output and mic (expected: the Firefox parent process; Chromium AudioService helpers), and confirm Arc's AppleScript tab URL support.
- Chrome mic input: confirm that the AudioService helper (not the main process) reports IsRunningInput during getUserMedia with a real mic. It was not observed here, because I made no real mic capture.
- Slack huddles in the browser: check whether app.slack.com's URL or title changes during a huddle. If it does not, Slack hints are unavailable and Slack falls back to the 3 s mic+output rule.
- Why bundleIDs=[com.google.Chrome.helper] picked only one of two matching helper objects: decide whether that is first-match semantics or a filter on audio-capable processes. Explicit object IDs avoid the question either way.

## R4 — Signing and distribution without a Developer ID

### R4.1a: What is the designated requirement (DR) of an app signed with a self-signed certificate, and is it the same across builds?

*Confidence: verified-locally*

The DR is `identifier "<bundle id>" and certificate leaf = H"<SHA-1 of the cert>"`. It came out identical for two different builds signed with the same cert, and each build satisfies the other's DR. So the identity TCC stores is bundle ID plus cert hash, with no cdhash and no path. Two consequences: re-issuing or rotating the cert changes the hash and breaks every existing grant, and changing the bundle ID breaks them too.

**Evidence.** Made a self-signed cert with openssl (CN=calltap Release, EKU=codeSigning, critical) in a temp keychain under the scratch folder. Built two different Swift binaries into TapTest.app and signed each with `codesign --options runtime --entitlements ent.plist --keychain $K -s "calltap Release"`. `codesign -d -r-` gave the same DR for both builds: `designated => identifier "io.github.tinkpa.calltaptest" and certificate leaf = H"7f7bce4be33bcf947694d445b00e2b6a6221b251"`. The cdhashes differed (bc1015... vs 24c7a4...). `codesign --verify -R="<build1 DR>" build2/TapTest.app` printed "build2 satisfies build1 DR". `codesign --verify --strict` printed "valid on disk / satisfies its Designated Requirement" even though the cert is untrusted (`find-identity` shows CSSMERR_TP_NOT_TRUSTED). TeamIdentifier=not set.

Sources: local: <scratch>/r4/build1, build2

### R4.1b: How does ad-hoc signing compare?

*Confidence: verified-locally*

An ad-hoc signature has no stored DR. The implicit DR is `cdhash H"..."`, which changes on every build, so build 2 never satisfies build 1's DR. TCC sees each rebuild as a new app and the grants are lost. The current prototype binary ~/Developer/calltap/calltap is ad-hoc (implicit DR `cdhash H"76517742..."`), which explains why its grants break on rebuild.

**Evidence.** `codesign -s -` on copies of both builds gave `# designated => cdhash H"52fe6109..."` and `cdhash H"98812d77..."`. `codesign --verify -R='cdhash H"52fe..."' adhoc2` failed with "code failed to satisfy specified code requirement(s)" (exit 3). `codesign -dv` on the prototype shows Signature=adhoc.

Sources: local codesign output

### R4.1c: Does TCC key mic / system-audio / speech grants on the DR, so grants survive updates signed with the same self-signed cert?

*Confidence: documented*

Very likely yes. TCC stores a csreq (the DR) for each client and checks the running code against it. Apple DTS says macOS tracks code identity by the DR and recommends a stable signing identity, "ideally one issued by Apple". That wording does not require an Apple anchor. Developer reports say a self-signed cert pins identifier plus leaf hash and grants survive rebuilds. The author's own Carrier.app is self-signed with the same DR form (`identifier "local.carrier" and certificate leaf = H"71ef8d..."`), and the author's Architecture_Layer_Contracts.md records that recompiling it keeps its grants. That record covers Calendar, Reminders, Contacts, Automation, FDA and so on, but not mic, AudioCapture or Speech. I could not watch a mic, AudioCapture or Speech grant survive a rebuild here: getting the first grant needs a GUI consent prompt, and I could not read the TCC.db (no FDA; on macOS 27 the user TCC.db lives in a protected container).

**Evidence.** WebFetch of developer.apple.com/forums/thread/795739 (Quinn): "macOS tracks code identity using the code's designated requirement. Ad hoc signed code does not include a stable DR...". Search results also turned up the blog nickboy 'tcc cdhash trap' and the openclaw docs (platforms/mac/permissions.md): a self-signed cert pins identifier plus leaf hash, and permissions persist across rebuilds. Local: `codesign -d -r- /Applications/Carrier.app` shows the leaf-hash DR, and ~/Documents/20_Areas/00_Meta_System/Architecture_Layer_Contracts.md §L0 says the DR is not tied to path or cdhash and that recompiling keeps the grants. `sqlite3 ~/Library/Application Support/com.apple.TCC/TCC.db` gave "unable to open database".

Sources: https://developer.apple.com/forums/thread/795739; https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements; https://nickboy-github-io.pages.dev/posts/tcc-cdhash-trap/; https://docs.openclaw.ai/mac/permissions; local: ~/Documents/20_Areas/00_Meta_System/Architecture_Layer_Contracts.md (L0 section)

### R4.1d: Cert lifetime: what happens when the self-signed cert expires?

*Confidence: verified-locally*

codesign will not sign with an expired identity: it reports 'no identity found', both by name and by SHA-1. Apple's timestamp server does timestamp self-signed signatures (`--timestamp` worked and gave a Timestamp= line). Signing every release with `--timestamp` therefore pins the signing time, so code signed while the cert was valid should still verify after it expires. I did not test that verification. Make the cert very long-lived (e.g. 30 years) so it never needs rotating. Rotating would change the leaf hash and reset every user's grants.

**Evidence.** Expired test cert (2020-2021) imported fine; `find-identity` listed it as CSSMERR_TP_CERT_EXPIRED, and `codesign -s "calltap Expired"` / `-s <sha1>` both gave "no identity found". `codesign --timestamp ... -s "calltap Release"` then `codesign -dvv` printed "Timestamp=Dec 3, 2026 at 8:45:58 PM".

Sources: local codesign output

### R4.2a: Hardened runtime + self-signed: which entitlements does mic / audio capture need?

*Confidence: documented*

Microphone: a hardened-runtime app must carry `com.apple.security.device.audio-input`. Without it the mic is denied silently, with no prompt. Core Audio process taps (system audio): no hardened-runtime entitlement is documented. They need `NSAudioCaptureUsageDescription` in Info.plist and the system-audio TCC consent; the SDK header only marks AudioHardwareCreateProcessTap as API_AVAILABLE(macos(14.2)). Speech (SFSpeechRecognizer / SpeechAnalyzer) and Foundation Models need no entitlement in a non-sandboxed app, only `NSSpeechRecognitionUsageDescription`. A self-signed signature carries entitlements like any other: `codesign -d --entitlements -` showed the audio-input key on the self-signed test app. None of these entitlements are restricted ones that need an Apple provisioning profile, so self-signing does not block any of them.

**Evidence.** Signed a test app with ent.plist containing com.apple.security.device.audio-input=true and read it back. SDK: CoreAudio.framework/Headers/AudioHardwareTapping.h shows `AudioHardwareCreateProcessTap ... API_AVAILABLE(macos(14.2))` and no entitlement note. Did not run a live mic test because it would raise a TCC prompt.

Sources: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input; SDK header AudioHardwareTapping.h

### R4.2b: Does library validation get in the way of Sparkle.framework when the app is self-signed?

*Confidence: verified-locally*

Only if library validation is turned on explicitly. A self-signed binary has no Team ID. With plain hardened runtime (flags=0x10000(runtime)), it loaded a dylib in Contents/Frameworks whether that dylib was signed with the same self-signed cert or ad-hoc, launched both from a shell and via `open`. With the explicit library-validation flag (`-o runtime,library`, flags 0x12000), dyld refused even a dylib signed with the same cert: 'mapping process and mapped file (non-platform) have different Team IDs'. Rules for calltap: sign with `-o runtime` only, never `library`. Re-sign Sparkle's helpers with our cert, inside-out and without --deep. The `com.apple.security.cs.disable-library-validation` entitlement is not needed.

**Evidence.** Experiment in <scratch>/r4/fw: `./host` with ad-hoc dylib printed hi (exit 0). LV.app opened via `open` printed hi with both the ad-hoc and the same-cert dylib. After `codesign -o runtime,library` the run aborted with exit 134 and the dyld message quoted above, for both dylibs. Sparkle docs: "If you enable Library Validation... the system may not let your application load Sparkle."

Sources: https://sparkle-project.org/documentation/; https://sparkle-project.org/documentation/sandboxing/

### R4.3: Gatekeeper on macOS 15+/26/27: what does a user have to do to open an unnotarized downloaded app?

*Confidence: documented*

Since macOS 15, Control-click > Open no longer bypasses Gatekeeper. The user must: (1) try to open the app and dismiss the 'could not verify' alert (Done, not Move to Trash); (2) go to System Settings > Privacy & Security > Security and click Open Anyway, which is offered for about an hour after the attempt; (3) authenticate with their password; (4) click Open in the final dialog. This is needed once per quarantined copy. Alternative for technical users: `xattr -dr com.apple.quarantine /Applications/calltap.app`. Eclectic Light advises against stripping quarantine in general. A self-signed signature gets no better Gatekeeper treatment than ad-hoc: spctl rejects both and shows the cert CN as origin. Its benefit is stable TCC identity and Sparkle/brew update matching, not Gatekeeper. All code must be signed (ad-hoc at least) with an intact signature, otherwise it is blocked outright. The global 'Anywhere' option via `spctl --master-disable` is documented as unsupported and should not be suggested. Quarantined apps run from ~/Downloads or a DMG get translocated, so the install docs must say to drag the app into /Applications first.

**Evidence.** Local: `spctl -a -vvv -t exec build1/TapTest.app` printed 'rejected / origin=calltap Release'; the ad-hoc copy was also rejected. `syspolicy_check distribution` listed 'Notary Ticket Missing' (Fatal). Web: Apple Mac User Guide mh40616 describes the Open Anyway steps ('available for about an hour after you try to open the app') with a login password. Apple DTS in forum thread 768376 says macOS 15 removed Control-click > Open as a Gatekeeper bypass. Eclectic Light (2026-08-11, tested Tahoe 26.6.1) covers the signing requirement, the Anywhere and Developer Tools options, and the xattr advice. I did not open a quarantined app in the GUI here.

Sources: https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unidentified-developer-mh40616/mac; https://developer.apple.com/forums/thread/768376; https://eclecticlight.co/2026/08/11/how-can-you-run-code-that-hasnt-been-notarised/

### R4.4: Homebrew policy on unsigned/unnotarized casks, --no-quarantine, and what a `brew install --cask tinkpa/tap/calltap` user sees

*Confidence: verified-locally*

(a) Official homebrew/cask is closed to us. Homebrew 5.0.0 deprecated casks that fail Gatekeeper, and 6.0.0 said they were 'on track to be disabled in September 2026'. In 7.0.11 the deprecate/disable reason is `:fails_gatekeeper_check`, and the cask signing audit always runs for official taps; our app fails spctl. (b) Third-party taps are allowed. `audit_signing` returns early unless the tap is official or `--signing` is passed. (c) `--no-quarantine` / `--quarantine` are gone from Homebrew 7.0.11: no reference in the Library source and nothing in `brew install --help`. Every cask download is quarantined via LaunchServices with agent 'Homebrew Cask'. (d) Tap trust (6.0+): untrusted third-party tap code is refused, but naming the cask fully qualified in install/upgrade counts as explicit consent and auto-trusts it ('Trusted cask tinkpa/tap/calltap'). So `brew install --cask tinkpa/tap/calltap` taps, trusts, installs to /Applications with quarantine, and shows the cask `caveats`. The first launch then hits the Gatekeeper Open Anyway flow (R4.3). (e) On `brew upgrade`, if the old app was user-approved or unquarantined and the new app satisfies the old app's DR (`signing_identity_match` uses SecRequirement), Homebrew copies the user-approval bit forward, so there is no new prompt. An ad-hoc cdhash DR would give `:signer_changed` ('macOS may prompt at next launch'). A stable self-signed cert therefore also makes brew upgrades prompt-free.

**Evidence.** `brew --version` printed 'Homebrew 7.0.11'. `grep -rn no.quarantine` over the Library found nothing outside one comment. Code read: Library/Homebrew/cask/audit.rb:634 `return if !cask.tap&.official? && !signing?`; deprecate_disable.rb:31 `fails_gatekeeper_check: "does not pass the macOS Gatekeeper check"`; extend/os/mac/cask/quarantine.rb (cask! always sets quarantine; signing_identity = designated_requirement; signing_identity_match = requirement_match); cask/upgrade.rb:318-339 and 471-483 (release / signer_changed); trust.rb explicitly_allowed?/trust_fully_qualified_items!. Web: brew.sh 6.0.0 notes on Gatekeeper casks and tap trust; Workbrew and press coverage of 5.0.0 deprecating --no-quarantine. I found no confirmation that the September 2026 disable actually ran.

Sources: https://brew.sh/2025/11/12/homebrew-5.0.0; https://brew.sh/2026/06/11/homebrew-6.0.0/; https://workbrew.com/blog/what-homebrew-5-0-0-means-for-your-mac-fleet; local: /opt/homebrew/Library/Homebrew/{cask/audit.rb,cask/upgrade.rb,cask/quarantine.rb,extend/os/mac/cask/quarantine.rb,trust.rb}

### R4.5: Does Sparkle 2 work for an unnotarized, self-signed app?

*Confidence: documented*

Yes. Reading Sparkle 2.10.1 (latest, 2026-10-25): (1) For an app update, SUUpdateValidator accepts the update if EITHER the EdDSA signature checks out against the OLD app's SUPublicEDKey OR the new bundle satisfies the old bundle's DR (`SecCodeCopyDesignatedRequirement` + `SecStaticCodeCheckValidityWithErrors`). With our cert, that DR is identifier + leaf hash, the same check that passed locally between build1 and build2. If the host is code signed, the update must be code signed too. (2) The Developer-ID fallback path (codeSignatureIsValidAtDownloadURL...MatchesDeveloperIDTeam) needs a Team ID and never applies to us, so we cannot rotate the EdDSA key using a Developer-ID-signed DMG. If the EdDSA key is lost, the only rotation path is the cert-DR match (or vice versa); never rotate both at once. (3) The installer calls `releaseItemFromQuarantineAtRootURL` on the new bundle, so Sparkle updates launch without a Gatekeeper prompt. (4) With no Team ID, `_canPerformSafeAtomicSwap` is YES and Sparkle runs `gktool scan`; a scan failure is only logged. (5) Non-sandboxed apps need no installer/downloader XPC settings. Re-sign Autoupdate, Updater.app and both XPC services, then the framework last, with our identity and `-o runtime`, no --deep. Security note: because the cert DR alone also authorizes an update, the cert private key is a second update-signing key, as sensitive as the EdDSA key. Optional hardening: `SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction`. Sparkle is not notified when the running app is translocated (it fails silently), which is another reason to require install to /Applications.

**Evidence.** Fetched Sparkle 2.10.1 sources with `gh api` into <scratch>/r4/sparkle-src. SUUpdateValidator.m:338-374 ('Either DSA must be valid, or Apple Code Signing must be valid'). SUCodeSigningVerifier.m:26-80 (DR match) and :349-363 (Developer ID fallback needs a Team ID). SUPlainInstaller.m:48-53 (release quarantine), :94-118 (gktool), :361-365 (atomic swap when bundleTeamIdentifier == nil). Docs: sparkle-project.org/documentation and /sandboxing (re-sign commands, no --deep).

Sources: https://github.com/sparkle-project/Sparkle/tree/2.10.1; https://sparkle-project.org/documentation/; https://sparkle-project.org/documentation/sandboxing/

### R4.6: GitHub Actions recipe for importing a self-signed cert from a secret into a temp keychain, and pitfalls

*Confidence: verified-locally*

Recipe (macOS runner): K=$RUNNER_TEMP/build.keychain-db; `security create-keychain -p "$KPW" "$K"`; `security set-keychain-settings -lut 21600 "$K"`; `security unlock-keychain -p "$KPW" "$K"`; `echo "$CERT_P12_B64" | base64 -d > $RUNNER_TEMP/c.p12`; `security import $RUNNER_TEMP/c.p12 -k "$K" -P "$P12_PW" -T /usr/bin/codesign -f pkcs12`; `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KPW" "$K"`; sign with `codesign --force --options runtime --timestamp --keychain "$K" -s <SHA-1 of cert> ...`, inside-out; cleanup step with `if: always()`: `security delete-keychain "$K"` and remove the p12. Pitfalls: (1) A .p12 made by OpenSSL 3/4 with default settings fails `security import` with error -26276. Export with `openssl pkcs12 -export -legacy`, or export from Keychain Access. (2) `security create-keychain` with a relative name puts the keychain in ~/Library/Keychains, not the working dir. Always pass an absolute path. (3) `--keychain <file>` lets codesign find the identity without adding the keychain to the search list, so `security list-keychains -s` is not needed. (4) Without set-key-partition-list, codesign waits on a UI access prompt, which hangs on CI. (5) `find-identity -v` shows 0 valid identities because the cert is untrusted. Ignore that, and do not use add-trusted-cert, which needs authorization; codesign signs fine with an untrusted cert. Use the SHA-1 hash as the -s argument so a second cert with the same CN cannot be picked by mistake. (6) The cert needs EKU codeSigning (critical) and keyUsage digitalSignature, or codesign will not offer it as a code-signing identity. (7) `--timestamp` needs network to timestamp.apple.com. It works for self-signed certs; keep it, since it pins the signing time against cert expiry. (8) Never use `--deep`. Sign Sparkle helpers individually, then the framework, then the app.

**Evidence.** Ran the same sequence locally in the scratch folder. The default `openssl pkcs12 -export` (OpenSSL 4.0.3) gave 'SecKeychainItemImport: unknown error -26276'; the `-legacy` p12 imported. My first `create-keychain r4.keychain-db` (relative name) created ~/Library/Keychains/r4.keychain-db. I moved that stray file into the scratch folder and deleted it there with `security delete-keychain`. Signing with `--keychain $K` worked while `security list-keychains -d user` listed only login.keychain-db. find-identity showed CSSMERR_TP_NOT_TRUSTED with 0 valid identities, yet codesign succeeded. `--timestamp` worked. At the end both temp keychains were deleted and the search list was unchanged (login.keychain-db only).

Sources: local experiment: <scratch>/r4/

### Proposed spec changes

- §1 Decisions table, Signing row: replace 'Gatekeeper warning on first launch is accepted' with 'First launch needs System Settings > Privacy & Security > Open Anyway plus a password, once per install (Control-click > Open no longer works since macOS 15). Updates through Sparkle or `brew upgrade` show no further prompt because both carry approval forward when the new build satisfies the old DR.'
- §9 Stable signing bullet: replace '(certificate + bundle ID)' with the exact DR `identifier "io.github.tinkpa.calltap" and certificate leaf = H"<SHA-1 of calltap Release cert>"` (verified on macOS 27.2.1). Add: the cert is created once with 30-year validity, keyUsage=digitalSignature, EKU=codeSigning (critical); its SHA-1 goes in docs/SIGNING.md; re-issuing the cert or changing the bundle ID resets every user's mic/system-audio/speech grants, so treat both as permanent.
- §9 'Dev builds sign with the developer's own local cert of the same name': change to 'Dev builds sign with a separate local self-signed cert and the bundle ID io.github.tinkpa.calltap.dev'. Reason: a different cert under the same bundle ID gives a different DR for the same TCC client, and Apple DTS reports that TCC gets confused when builds with different identities share a bundle ID.
- §9: add the codesign rules: `codesign --force --options runtime --timestamp --keychain <kc> -s <cert SHA-1>`, signed inside-out (Sparkle Installer.xpc, Downloader.xpc with --preserve-metadata=entitlements, Autoupdate, Updater.app, Sparkle.framework, then the app); never `--deep`; never `-o library` (explicit library validation refuses every dylib in a no-Team-ID process, including ones signed with our own cert; verified). No disable-library-validation entitlement needed.
- §9: add an entitlements file line: `com.apple.security.device.audio-input = true` (hardened runtime denies the mic silently without it). No other entitlements: process taps, Speech and Foundation Models need only the Info.plist usage strings already listed.
- §9 release.yml bullet: add the keychain recipe from R4.6, specifically: p12 exported with `openssl pkcs12 -legacy` (default OpenSSL 3/4 p12 fails `security import` with -26276), keychain at an absolute $RUNNER_TEMP path, `set-key-partition-list` before codesign, `--keychain` instead of editing the search list, `security delete-keychain` in an `if: always()` step. Secrets: CALLTAP_CERT_P12_B64, CALLTAP_CERT_P12_PASSWORD, SPARKLE_ED_PRIVATE_KEY. State that the cert private key counts as an update-signing key: Sparkle 2 accepts an update if EITHER EdDSA verifies OR the new app matches the old DR.
- §9 Sparkle: add Info.plist keys `SUPublicEDKey`, `SUFeedURL`, `SUEnableAutomaticChecks=NO` until onboarding opt-in (§11), optional `SURequireSignedFeed=YES`. Add the note: the Developer-ID key-rotation fallback does not exist for us, so the EdDSA private key and the cert private key are each kept in two places (GitHub secret + author's personal-vault), and never rotated in the same release.
- §9 Homebrew: replace 'bump the cask in tinkpa/homebrew-tap' with 'bump the cask in tinkpa/homebrew-tap (third-party tap only: homebrew/cask rejects casks that fail Gatekeeper, and `--no-quarantine` no longer exists in Homebrew 7). The cask has `caveats` explaining Open Anyway and the optional `xattr -dr com.apple.quarantine /Applications/calltap.app`; it must not strip quarantine in a postflight. README install line: `brew install --cask tinkpa/tap/calltap` (fully qualified, which auto-trusts the cask under Homebrew 6+ tap trust).'
- §9: add docs/INSTALL.md with: drag the app into /Applications before first launch (a translocated app run from the DMG or Downloads breaks Sparkle updates silently), then the four Open Anyway steps. Do not mention `spctl --master-disable`.
- §10 Manual release checklist: replace 'update preserves permissions' with three checks: (a) install vN, grant Microphone, System Audio Recording and Speech Recognition; update to vN+1 via Sparkle; confirm all three stay granted with no prompt and no Gatekeeper dialog; (b) the same via `brew upgrade --cask`; (c) `codesign -d -r-` on the release equals the DR recorded in docs/SIGNING.md (also automated in release.yml).
- §12 Migration: add 'The prototype binary is ad-hoc signed (implicit DR = cdhash), so its grants are tied to that exact build; the app gets its own fresh grants under io.github.tinkpa.calltap and the prototype's TCC rows can be reset once the LaunchAgent is unloaded.'

### Open items

- Live proof that Microphone, kTCCServiceAudioCapture (process tap) and Speech Recognition grants survive a rebuild signed with the same self-signed cert. Granting needs someone at the console to answer the prompts. Test: build v1 with the R4 recipe, grant all three, rebuild v2 with a code change, swap it in, and check that capture works with no prompt. Repeat once with an ad-hoc v2 to confirm the grants are lost.
- Whether a quarantined self-signed (unnotarized) app on macOS 26/27 shows the 'Open Anyway' button in Privacy & Security exactly as Apple's guide describes, and whether the button needs a password or accepts Touch ID. This was not exercised in the GUI here.
- Whether Gatekeeper honours Homebrew's copied 'user approved' quarantine bit on `brew upgrade` for an unnotarized app, i.e. no prompt after upgrade. The code path exists in Homebrew 7.0.11 but was not run end-to-end.
- How signatures made by the self-signed cert verify after the cert expires: are timestamped signatures still valid for TCC, Sparkle and Gatekeeper? codesign refuses to sign with an expired cert, and verification past expiry was not tested. Mitigation already in spec_changes: 30-year cert plus --timestamp.
- Process tap (AudioHardwareCreateProcessTap) under hardened runtime with a self-signed cert: confirm no entitlement beyond NSAudioCaptureUsageDescription is needed. R2 owns the prompt itself.
- Whether Homebrew actually disabled Gatekeeper-failing official casks in September 2026. It does not affect our own tap, but README wording should match.
- The author must create the release cert (once, kept in personal-vault plus GitHub secrets) and the Sparkle EdDSA key pair. These are irreversible identity choices, so the author should make them, not an agent.

## R5 — Landscape and naming

### R5.1a Open-source tools that use Core Audio process taps (CATapDescription / AudioHardwareCreateProcessTap)

*Confidence: documented*

There are many of them now, and the design we chose (process tap plus a separate microphone track) is the norm among new Swift apps. The ones worth studying are below. Star counts and push dates were read with gh on 2026-12-03.
- insidegui/AudioCap (BSD-2-Clause, 514 stars, last push 2025-08; issues disabled). The standard sample code: a tap inside a private aggregate device. It uses private TCC SPI (TCCAccessPreflight/Request for kTCCServiceAudioCapture), loaded with dlsym behind a build flag, to check the permission before asking.
- makeusabrew/audiotee (no license, 95 stars). A CLI that writes tap PCM to stdout. It has no LICENSE file (issue 'Could you add a LICENSE file') and also an issue that the mic prompt never appears on first run.
- tobi/recorder (MIT, 39 stars). A menu-bar app with a global tap on the left channel and the mic on the right. It does memcpy only in the IOProc and uses a lock-free SPSC ring buffer, has a watchdog for the macOS 26 zero-buffer tap regression, and calendar-based end notifications. Its docs/research-notes.md is a 1,500-line SDK-checked design note.
- jhammant/maccap (MIT, 32 stars). Two channels and Apple SpeechTranscriber, one instance per side. Crash-safe AAC ADTS segments. It reads the AirPods sample rate live and checks it against the real frame rate every 10 s. It warns when the remote side stays silent while you talk, because a denied System Audio permission records silence. It drops echo lines from your side on speakerphone. Its README says the tap hears avconferenced (FaceTime) and callservicesd (iPhone calls), which ScreenCaptureKit cannot.
- pasrom/meeting-transcriber (MIT, 277 stars, active). The best detection design found (see R5.1c). WhisperKit or Parakeet (FluidAudio), two-track diarization, echo-bleed detection.
- tingyulu/MyParrot (MIT, 33 stars). Stereo split (them left, you right). Relabels the real sample rate for Bluetooth HFP. Uses whisper.cpp and SpeechAnalyzer. Notes that iCloud Drive re-applies xattrs that break code signatures.
- turantekin/Parrot (GPL-3.0, 133 stars). Core Audio taps on 15+, ScreenCaptureKit on 14. WhisperKit or FluidAudio. Sparkle.
- fmasi/parley (AGPL-3.0). Two streams, SpeechAnalyzer or Parakeet, FluidAudio diarization.
- PhantomYdn/hark (MIT, 25 stars). A CLI for per-app, system and mic capture, with a ScreenCaptureKit fallback backend.
- backpropghost/calltape (non-commercial 'source-available', 2 stars). Almost our exact product: detects through Core Audio process activity on avconferenced and WhatsApp, taps the call process, uses AVAudioEngine for the mic, then SpeechAnalyzer and Foundation Models. Enriches from the call log and Contacts. macOS 15+. Mixes to one mono file, so no two tracks.
- pablocaviglia-uy/calltap (no license, 0 stars, Swift, created 2026-10-29). Called 'CallTap', a menu-bar call recorder with process taps, a notification that offers Record, and Me/Them transcripts on macOS 26. See R5.3 and R5.4 for what it does well.
- Also: zhiii0x/MultitrackTap, mikaelvesavuori/recordit, Recappi/sdk (Rust, cross-platform capture SDK).

**Evidence.** `gh search code CATapDescription` returned about 80 repos (AudioCap, audiotee, tobi/recorder, Recappi/sdk, turantekin/Parrot, PhantomYdn/hark, fmasi/parley, jhammant/maccap and others). `gh api repos/<r>` gave license, stars and push date. I read the READMEs of all the repos listed. I read tobi/recorder docs/research-notes.md §8, where risk 1 is the 'macOS 26.x zero-buffer tap regression … delivers all-zero PCM … while IOProc keeps firing'. I read pablocaviglia-uy/calltap's README, AudioApps.swift and file tree. The calltape README table says 'Detect: Core Audio process activity on com.apple.avconferenced and WhatsApp'.

Sources: https://github.com/insidegui/AudioCap; https://github.com/makeusabrew/audiotee; https://github.com/tobi/recorder/blob/main/docs/research-notes.md; https://github.com/jhammant/maccap; https://github.com/pasrom/meeting-transcriber; https://github.com/tingyulu/MyParrot; https://github.com/turantekin/Parrot; https://github.com/fmasi/parley; https://github.com/PhantomYdn/hark; https://github.com/backpropghost/calltape; https://github.com/pablocaviglia-uy/calltap; https://developer.apple.com/forums/thread/825780

### R5.1b Larger open-source local meeting-notes apps (capture method, transcription engine, complaints)

*Confidence: documented*

- Zackriya-Solutions/meetily (MIT core with a paid PRO tier, 33.3k stars, Rust/Tauri, 436 open issues). Whisper.cpp or Parakeet, Ollama summaries. Its code calls AudioHardwareCreateProcessTap. Automatic meeting detection is a PRO feature and an open community request (13 comments). Top complaints: the app does not request the microphone permission on macOS, mic input missing, long conversations fail, GPU not used.
- fastrepl/anarlog, formerly Hyprnote (MIT client with commercial enterprise parts, 10k stars, Rust/GPUI; issues disabled). Detection (apps/desktop-gpui/src/meeting/automation/detect.rs): any app that has used the mic for 15 s becomes a meeting. There is a 10-minute cooldown per app, a built-in ignore list (VSCode and others) and user ignore/include lists.
- yazinsai/OpenOats (MIT, 2.7k stars, Swift). Press Start for two tracks, echo removal, Parakeet. The most-discussed bug is 'Failed to start system audio: Unable to inspect system audio tap format (OSStatus 560947818)' on Jabra headsets. Their fix: use stream 0 and reject an unknown tap ID even when creation returns success. Other complaints: re-transcription overwrote the original transcript and destroyed speaker turns; diarization only gives you/them; Zoom produced only my voice.
- Muesli-HQ/muesli (MIT, 1.7k stars). Process tap with a ScreenCaptureKit fallback. Calendar plus optional camera/mic activity detection. Many ASR backends, including apple-speech. Request: 'Ignore meetings less than 1 min'.
- scosman/Biscotti (NOASSERTION, 551 stars). WhisperKit and SpeakerKit. Detects Teams and auto-stops. Open issues: VoiceProcessingIO on the mic plus forcibly reclocking the output device made Teams' own mic drop to zero; mic volume drops when recording starts; the system tap dies silently when AirPods switch A2DP to HFP mid-recording, and also on a volume keypress during HFP; manual recording sometimes fails with 'nope' (0x6E6F7065).
- silverstein/minutes (MIT, 1.6k stars, Rust). Opt-in auto-record for Teams and Zoom based on mic activity in the app's process family. 'stop_when_call_ends' with a 30 s countdown that offers 'Keep recording'. Complaints: recordings run for hours after the call ends; the system stem only separates local from remote; IOWorkLoop overload restarts the mic.
- RecapAI/Recap (MIT, 720 stars, last push 2026-02, a proof of concept). Core Audio taps, WhisperKit, Ollama. Detects meetings with ScreenCaptureKit window titles; open issue 'Meeting detection doesn't seem to work'; 'Retry Summarization triggers an entirely new transcription'.
- matthartman/ghost-pepper (no license, 3.2k stars). AVAudioEngine plus ScreenCaptureKit, WhisperKit/FluidAudio, Sparkle. Gatekeeper 'Apple could not verify' issue; mic permission prompt never appears.
- Others: roblibob/minute, paberr/ownscribe (Python CLI), Marvinngg/ambient-voice (SpeechAnalyzer), tancheng33/tingo (zh/ja/ko), metagrover/pluto.
No large project transcribes with Apple speech only. Most use WhisperKit, Parakeet (FluidAudio) or whisper.cpp. maccap, calltape and ambient-voice show that SpeechTranscriber can carry a whole product.

**Evidence.** READMEs fetched with gh and grepped for capture, engine and detection keywords. Issues listed with `gh issue list --search sort:comments-desc`, and I read the bodies of OpenOats 'Unable to inspect system audio tap format', Biscotti 'A2DP -> HFP', 'VoiceProcessingIO', 'Manual recording captures no audio', and minutes 'Auto-stop recording when Zoom'. I fetched anarlog detect.rs and read DEFAULT_THRESHOLD_SECS=15 and COOLDOWN=10*60.

Sources: https://github.com/Zackriya-Solutions/meetily; https://github.com/fastrepl/anarlog; https://github.com/yazinsai/OpenOats; https://github.com/Muesli-HQ/muesli; https://github.com/scosman/Biscotti; https://github.com/silverstein/minutes; https://github.com/RecapAI/Recap; https://github.com/matthartman/ghost-pepper

### R5.1c How existing projects detect calls, and what is better than our mic+output rule

*Confidence: verified-locally*

Seen in the wild, four approaches:
(1) Mic in use by a known or unignored app for N seconds: anarlog 15 s, minutes, Granola, MacWhisper, calltape, pablocaviglia CallTap.
(2) Window titles through CGWindowListCopyWindowInfo or ScreenCaptureKit: Recap, MacWhisper. Both need Screen Recording permission and are flaky.
(3) Calendar events through EventKit: Granola, Muesli, Biscotti, tobi/recorder.
(4) IOKit power assertions: pasrom/meeting-transcriber. This needs no permission. Teams, Zoom and Webex hold named assertions during a call. Chromium-based browsers (Chrome, Edge, Arc, Brave, Electron) hold a NoIdleSleepAssertion named "WebRTC has active PeerConnections" for the length of a WebRTC call, which is different from the "Playing audio" and "Video Wake Lock" a browser holds for video. Safari never creates that assertion; pasrom handles Safari through mic input on com.apple.WebKit.GPU, attributed to Safari with the private responsibility SPI (it is compiled out of their App Store build). pasrom also found that Teams releases and recreates its 'Call in progress' assertions 3–9 s apart for back-to-back calls, so a grace timer alone merges two calls into one recording. They separate calls by assertion ID.
On this Mac, `pmset -g assertions` ran unprivileged and listed per-process assertions. Chrome playing a video showed 'Playing audio' and 'Video Wake Lock'. coreaudiod's output assertion showed 'Created for PID: 65962', which is the 'Google Chrome Helper' process (ppid = Chrome). So browser audio belongs to a helper process, and grouping by process family is required. Our §6.1 mic+output rules with micAloneStarts are stricter than everyone else's mic-only rule, and they were paid for with real incidents, so keep them. Power assertions are the cheap, permission-free MeetingHint that §6.2 is missing.

**Evidence.** pasrom docs/architecture/detection.md (fetched, 12 dense lines) describes PowerAssertionDetector, MicInputDetector, the WebRTC assertion name, Safari via com.apple.WebKit.GPU, and back-to-back Teams (issue #765). Run on this Mac: `pmset -g assertions` gave 'pid 65865(Google Chrome): NoIdleSleepAssertion named: "Playing audio"' and 'coreaudiod … Created for PID: 65962'. `ps -p 65962` showed '…Google Chrome Helper (Aperitif).app…', PPID 65865. I did not observe a live WebRTC call.

Sources: https://github.com/pasrom/meeting-transcriber/blob/main/docs/architecture/detection.md; https://github.com/fastrepl/anarlog/blob/main/apps/desktop-gpui/src/meeting/automation/detect.rs; https://github.com/silverstein/minutes/blob/main/docs/call-auto-record.md

### R5.2 Commercial references: UX worth copying

*Confidence: documented*

- Granola: prompts are its own pop-up windows in the top-right, not native notifications, so Focus and alert styles cannot hide them. The title depends on the app: 'Huddle detected' for Slack, 'Call detected' for FaceTime/WhatsApp, 'Meeting detected' otherwise. The body names the app holding the mic. Calendar prompts and ad-hoc prompts look different (solid vs dashed bar). A call that starts within 15 minutes of a calendar event takes that event's name. You can mute auto-detected prompts per app. It never records without a click, and its docs admit end detection is unreliable ('click the stop button').
- MacWhisper: 'Meeting Detected' notification for Zoom, Teams and Webex is opt-in beta, and the vendor warns of possible data loss and recommends manual recording for critical meetings. It needs Screen Recording and is not available in the App Store build.
- Audio Hijack: in 4.5.4/4.5.6 it added the macOS 26 Phone.app as a VoIP source (bundle ID com.apple.mobilephone, which I confirmed exists on this Mac) and worked around a macOS 26 bug where a mid-capture output sample-rate change corrupts audio. Its 'known issue' says FaceTime or Phone capture can produce silence. It has per-session schedules and silence monitoring.
- Krisp: I found no official documentation of its auto-record prompt. Users report it starts automatically when a meeting starts, and it opens the meeting page after the call.
- From the open-source apps: minutes' end-of-call countdown with a 'Keep recording' button; pasrom's consent prompt mirrored as a menu-bar item ('Record This Meeting' / 'Don't Record') so a hidden notification can still be answered, where a click on the notification body is NOT treated as an answer, a 'Never for this app' deny list, and a menu-bar badge while a question is open; tobi/recorder's 'meeting ended — still recording' alert at the calendar end time.
What to copy: an in-app panel (NSPanel) as the Ask surface instead of depending on UNNotification; app-specific wording; a per-app 'Never' option; the menu-bar mirror; a countdown with Keep before auto-stop in uncertain cases.

**Evidence.** WebFetch of docs.granola.ai notifications.md. WebSearch of the MacWhisper helpscout article. WebFetch of the Rogue Amoeba Audio Hijack release notes (4.5.3/4.5.4/4.5.6/4.6.1). `ls /System/Applications` and `defaults read` gave Phone.app = com.apple.mobilephone. `pgrep` shows callservicesd (pid 682) and avconferenced (pid 897) running.

Sources: https://docs.granola.ai/help-center/taking-notes/notifications; https://docs.granola.ai/help-center/taking-notes/transcription; https://macwhisper.helpscoutdocs.com/article/30-record-meetings; https://rogueamoeba.com/audiohijack/releasenotes.php

### R5.3 Name check for 'calltap'

*Confidence: verified-locally*

The name is taken in a way that matters. Rename before going public.
(a) Trademark: CALLTAP is a USPTO word mark, serial 98453711, Class 9 (software). Third-party trademark sites report it registered 2024-12-17 (reg. 7613572) to FathomTel, Inc. for a phone call recorder app. This is the same product category. I did not confirm it on USPTO's own site.
(b) That product, 'Record Phone Calls - CallTap', an iOS app (id1413904420), is live at calltap.app, which says it is shutting down 2026-12-31. The mark stays live after the service ends.
(c) GitHub: pablocaviglia-uy/calltap is a public 'CallTap' macOS menu-bar call recorder using process taps, created 2026-10-29. That is an identical product and name. The user/org 'calltap' exists (repo calltap/calltap, 2024). backpropghost/calltape is a near-identical product name. tuann04/calltap is a 'dual-track call recorder' for web voice agents. The author's own TINKPA/calltap is private.
(d) Homebrew: no formula or cask named calltap (both API lookups 404).
(e) Domains: calltap.com is registered since 2011, GoDaddy, parked at Afternic (for sale). calltap.app belongs to the FathomTel service. calltap.io and calltap.dev did not resolve.
Three alternatives, checked the same way: CallDuet, CallPair, CallStem. None has a GitHub repo, a Homebrew formula/cask, a Mac or iOS App Store app of that name, or a trademark hit in a web search. Domains: callduet.app and callduet.io free (callduet.com registered); callpair.app and callpair.io free (callpair.com on Cloudflare); callstem.app and callstem.io free (callstem.com parked). Rejected: Sidecall (Mac App Store 'Sidecall by Candlefish'), Twotrack (GitHub libraries plus a Mac app 'TwoTrack'-like name collision), BothSides (bothsides.com/.app/.io all taken, GitHub uses), Earwitness (an existing 'earwitnessai' macOS voice-to-text repo), DuoCall (WhatsApp-style app repos). My pick is CallDuet: it says 'two voices' and suits the two-track design. CallPair is second.

**Evidence.** `gh search repos calltap` and `gh api repos/...` for each hit. `curl formulae.brew.sh/api/{formula,cask}/calltap.json` returned 404/404. iTunes Search API, mac and iOS, for each name. `dig NS` and `whois` for calltap.com/.app/.io/.dev. `curl https://calltap.app` page text: 'CallTap is shutting down … recording calls for journalists, lawyers…'. WebSearch for 'CallTap trademark' gave Justia serial 98453711 and Markinton reg. 7613572 / FathomTel. The same checks for the candidates, plus a WebSearch trademark query with no CallDuet/CallPair/CallStem hits.

Sources: https://trademark.justia.com/984/53/calltap-98453711.html; https://markinton.com/trademark/calltap-98453711; https://apps.apple.com/us/app/id1413904420; https://calltap.app; https://github.com/pablocaviglia-uy/calltap; https://github.com/backpropghost/calltape; https://github.com/calltap/calltap

### R5.4 What these projects teach that ARCHITECTURE.md misses or gets wrong

*Confidence: verified-locally*

1. Zero-buffer tap failure. On macOS 26/27 a tap plus its aggregate device can deliver all-zero buffers while the IOProc keeps firing. This happens after A2DP→HFP switches, sample-rate changes, a volume keypress in HFP, or long uptime (tobi research notes; Biscotti issue; also pasrom #693 and macparakeet #481). The prototype's watchdog (calltap.swift:237–263) only rebuilds when there have been no writes for 3 s, so it never fires in this case.
2. A denied System Audio permission records silence; it does not fail (maccap, pablocaviglia, tobi). There is no public preflight API; AudioCap uses private TCC SPI. §8 'live check' and the §6.1 Screen-Sharing guard currently cannot tell a denied permission from a quiet call.
3. Bluetooth and the sample rate. The aggregate device is clocked by the default output. When a BT headset drops to 16/24 kHz the tap can be labelled with the wrong rate (sped-up audio). pablocaviglia clocks the tap from the built-in output. maccap and MyParrot check the real frame rate against the nominal rate.
4. Do no harm to the call. Biscotti's VoiceProcessingIO on the mic and its forced output reclocking cut Teams' mic. Opening a BT headset mic that the call app is not using forces HFP (pablocaviglia).
5. Echo on speakerphone. The 'Me' track contains the remote voice, so the transcript repeats 'Them' lines as 'Me' (handled by maccap, OpenOats, pasrom).
6. Re-transcription must not overwrite (OpenOats). Retry must work per step (Recap).
7. Ask-mode delivery. Notifications can be denied, set to alert style None, or hidden by Focus or screen sharing. pasrom mirrors the prompt in the menu bar, and Granola uses its own panel.
8. Back-to-back calls in one app can merge into one recording (pasrom #765).
9. macOS 26 CATapDescription adds `bundleIDs` and `processRestoreEnabled`, which the SDK header describes as: tapped processes are saved 'by bundle ID when they exit' and restored 'when they start up again'. On 26 this can replace the prototype's re-resolve logic. The prototype also never sets `isPrivate = true` on the tap.
10. The macOS 26 Phone.app (com.apple.mobilephone) is missing from the catalog. maccap says iPhone calls play from callservicesd (an R2 overlap).
11. Distribution: on Sequoia and later, Ctrl-click → Open no longer bypasses Gatekeeper; users must use System Settings › Privacy & Security › 'Open Anyway' (ghost-pepper README). In-app onboarding cannot explain this because it runs after the hurdle. MyParrot: an .app kept in an iCloud-synced folder gets its signature broken by xattrs.
12. Licenses: Parrot is GPL, parley and daisy are AGPL, and audiotee, ghost-pepper and pablocaviglia/calltap have no license, so their code cannot be copied into an MIT repo. AudioCap (BSD-2), tobi/recorder, maccap, pasrom and MyParrot (MIT), and FluidAudio (Apache-2.0) are safe to learn from or borrow with attribution.

**Evidence.** Read calltap.swift lines 234–340 (stallLimit 3.0 based on secondsSinceLastWrite; CATapDescription with no isPrivate). Read the SDK CATapDescription.h on this Mac (macOS 27.2.1, SDK 27.2, Xcode 27.2): `bundleIDs` API_AVAILABLE(macos(26.0)), `processRestoreEnabled` API_AVAILABLE(macos(26.0)). AudioHardwareTapping.h: AudioHardwareCreateProcessTap API_AVAILABLE(macos(14.2)). Plus the issues and READMEs cited above.

Sources: https://github.com/tobi/recorder/blob/main/docs/research-notes.md; https://github.com/jhammant/maccap; https://github.com/scosman/Biscotti/issues; https://github.com/yazinsai/OpenOats/issues; https://github.com/pasrom/meeting-transcriber/blob/main/docs/architecture/detection.md; https://github.com/matthartman/ghost-pepper

### Proposed spec changes

- §1 'Decisions already made', row Name: replace 'calltap (name collision check in Phase 1)' with 'CallDuet (renamed from calltap: CALLTAP is a registered US trademark, Class 9, owned by FathomTel for a call-recorder app, and github.com/pablocaviglia-uy/calltap is an identical macOS product). Fallback: CallPair.' Then follow it through: §9 bundle ID io.github.tinkpa.callduet, cert name 'CallDuet Release', env vars CALLDUET_*, module prefix CallDuetCore, tap repo cask name. The decision is the author's.
- §3 'TapRecorder' bullet: replace 'when the target app is outputting but no buffers arrived for 3 s' with 'when the target app is outputting and, for 3 s, either no buffers arrived or every buffer was digital zero (peak < -120 dBFS). Rebuild BOTH the tap and the aggregate. Also rebuild on kAudioDevicePropertyNominalSampleRate or stream-format change of the aggregate's main sub-device, not only on default-output change.' Reason: the macOS 26/27 zero-buffer regression (IOProc keeps firing with zeros after A2DP→HFP, a rate change or a volume key), which the prototype's write-based stall check never sees.
- §5.2 add after 'Files are CAF…': 'Taps are created with isPrivate = true and muteBehavior = .unmuted. On macOS 26+ also set bundleIDs + processRestoreEnabled = true (CATapDescription, API_AVAILABLE macos 26.0) so an app restart mid-call is restored by the OS; the resolve() closure remains the 14.2–15 path. TrackRecorder measures the real frame rate against the declared rate every 10 s and records a mismatch as a rebuild reason (Bluetooth HFP 16/24 kHz relabelling).' Add `zeroBufferSeconds` and `rateMismatches` to TrackStats.
- §5.2 add a 'Do no harm' list: 'MicRecorder never enables voice processing (setVoiceProcessingEnabled), never changes any device's sample rate or volume, and never opens a Bluetooth input that no other process is using (it would force HFP on the user's headset); in that case it uses the built-in mic and notes it in the manifest.' Reason: Biscotti's VPIO and reclocking cut Teams' mic; pablocaviglia's HFP finding.
- §6.1 add rule 7 'Permission health': 'If the remote track is exactly digital zero for 60 s while the target is outputting and one rebuild did not help, mark the session `remoteSilentSuspectPermission`, show a one-time alert pointing to System Settings › Privacy › Screen & System Audio Recording, and never let the Screen-Sharing guard discard such a session.' Reason: a denied kTCCServiceAudioCapture records silence and there is no public preflight API; rule 6 would otherwise silently trash real calls.
- §6.1 rule 5: append 'A new call in the same app that starts within the 6 s stop window is a new session if the app's in-call power-assertion IDs changed (see §6.2 hints); fixture: Teams back-to-back call, assertions recreated 3–9 s apart.' Add this case to the §10 Detection fixture list.
- §6.2 replace 'Where the hint comes from (…) is research item R3' with 'First hint source (no permission): IOKit power assertions (IOPMCopyAssertionsByProcess). A Chromium-family browser holding a NoIdleSleepAssertion named "WebRTC has active PeerConnections" is a meeting hint; "Playing audio" / "Video Wake Lock" alone is a not-a-meeting hint. Safari has no such assertion; its mic runs in com.apple.WebKit.GPU (an XPC service, attribution to Safari needs responsibility lookup, R3). Browser process grouping is by process family (Chrome audio comes from a 'Google Chrome Helper' child, ppid = browser), not by the browser's main PID.' Add `assertionNames: [pid_t: [String]]` to AudioSnapshot.
- §5.3 / §6.1 AppCatalog: add the macOS 26 Phone app (com.apple.mobilephone) with micAloneStarts true and a tap target to be set by R2 (avconferenced or callservicesd), and list callservicesd as a candidate tap target for Continuity calls pending R2.
- §6.3 Ask mode: replace 'a notification says …' with 'a small non-activating NSPanel (own window, top-right) says "Recording <App> call — Keep / Don't record / Never for this app", mirrored as the first item of the menu-bar menu. A UNNotification is sent only when the panel cannot be shown. Clicking the panel or notification body is not an answer. "Never for this app" writes a per-app deny entry editable in Settings › Apps.' Reason: notifications can be denied, set to style None, or hidden by Focus or screen sharing (pasrom, Granola).
- §5.4 / §6.3: add `minKeepSeconds` (default 20) to DetectorTuning. Sessions whose detected call lasted less than this go to the Trash automatically with stop reason .tooShort (Muesli 'ignore meetings < 1 min', our own WeChat voice-blip history).
- §5.6 TranscriptMerger: add 'Echo suppression: a Me segment whose normalized text matches (≥ 0.8 token overlap) a Them segment overlapping it within ±1.5 s is dropped from transcript.md and counted in the manifest (echoDroppedSegments).' Reason: on speakerphone the mic re-captures the remote side (maccap, OpenOats, pasrom).
- §7 / §8 'Re-transcribe': add 'Re-transcribe never overwrites: the previous transcript.md and summary.md are moved to the Trash only after the new ones are written. Retry re-runs only the failed step and later steps (Retry summary does not re-transcribe).' Reason: OpenOats lost transcripts this way; Recap's retry re-ran everything.
- §8 Onboarding and §9: move the Gatekeeper explanation out of in-app onboarding into the README, the DMG background image and the release notes. Say that on macOS 15+ the user must use System Settings › Privacy & Security › 'Open Anyway' (Ctrl-click Open no longer bypasses it), and add 'do not run the app from an iCloud-synced folder; install to /Applications'. Reason: onboarding runs only after the Gatekeeper step, and iCloud xattrs break the signature (MyParrot).
- §4 / docs/CONTRIBUTING.md: add 'Do not copy code from GPL/AGPL or unlicensed projects (Parrot, parley, daisy, audiotee, ghost-pepper, pablocaviglia/calltap). AudioCap (BSD-2), tobi/recorder, maccap, pasrom/meeting-transcriber, MyParrot (MIT) and FluidAudio (Apache-2.0) may be referenced with attribution in docs/THIRD_PARTY.md.'

### Open items

- The author decides the new name (CallDuet / CallPair / CallStem / other). Before committing, check USPTO TESS directly (I only used Justia/Markinton and web search) and decide whether to buy callduet.app or callduet.io.
- Confirm on USPTO that CALLTAP reg. 7613572 is live and covers Class 9 software. This only matters if the author wants to keep the name anyway.
- The 'WebRTC has active PeerConnections' assertion was not seen on this Mac because no live meeting was running. Someone needs to join a Google Meet in Chrome, Edge and Arc and run `pmset -g assertions` (belongs to R3).
- Which process outputs iPhone (Continuity) and Phone.app audio, callservicesd or avconferenced, and whether it can be tapped: belongs to R2 and needs a real call.
- Whether Teams and Zoom on this Mac hold named in-call power assertions, and how stable their IDs are, needs a real call to fixture the back-to-back case.
- The zero-buffer regression and the A2DP→HFP behaviour need a real AirPods session to reproduce before writing the watchdog test. A test can simulate it with zero buffers, but the trigger itself is unverified locally.
- Phone.app was confirmed only as an installed bundle (com.apple.mobilephone). Its audio process during a call is unknown.
