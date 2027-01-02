---
name: verify-boom-speech
description: Verify actual Sonic Boom speech on this Mac mini through its speaker, the X6-C microphone and local Qwen3-ASR. Use for audible playback checks, spoken-word regressions or confirming a boom command or app action was heard. Requires an authorized live microphone test.
---

# Check Sonic Boom playback

Run the helper relative to this skill folder. Prefer a quiet interval, but allow unrelated background words. Use short, non-sensitive test sentences. The default check speaks with a local macOS voice through the installed boom command. It listens through the current default microphone for that playback, including a short lead and tail. No microphone audio file is saved by the helper.

    python3 references/verify.py --mini --voice Samantha "The blue train will arrive at the station in five minutes."

On this Mac mini, when the user wants the built-in speaker and X6-C microphone, add --mini. This selects the built-in output, checks it after Bluetooth connects and leaves it selected. It requires X6-C as the existing input. Without that flag the current default devices are used.

For authorized DeepSeek tests, --engine deepseek sends the phrase to the billed provider. For example, to check Mandarin with the speaker and microphone setup above, run

    python3 references/verify.py --mini --engine deepseek --voice stella "你好，今天的天气很好，我们一起去公园散步吧。"

For an app button, a specific engine, or a separate command, start the following in a live process. Wait for READY on stderr, then immediately trigger the expected speech once. Choose a duration long enough for the entire utterance (2–30 seconds). Collect the result. Keep provider use within the user's authorization.

    python3 references/verify.py --mini --listen 10 "The garden gate is open."

- The last JSON line compares the transcript with the expected text. Exit 0 requires all expected words in order, allowing extra background words. This ignores case and punctuation and checks Mandarin character by character. Use --strict for exact text including punctuation and case after trimming outer transcript whitespace. Exit 1 means mismatch or unverified playback. In automatic mode require playback_result to be spoken. This checks for a single new timing log entry for the requested engine and rejects fallback, interruption and ambiguous concurrent activity. Report whether the match was exact or contained extra audio. Do not quote unrelated background conversation. Extra words can include recognition errors, so use --strict when unexpected speech itself matters.
- For deliberately transformed text, use --expect with the intended audible wording. The expected string is never sent to ASR. Do not change it to fit a result.
- Exit 2 means the check could not run. Check microphone access, the active audio devices with system_profiler SPAudioDataType, and the local server at 127.0.0.1:8765/health. The intended setup is built-in Mac mini output and X6-C Bluetooth input. Do not silently switch devices, change volume or unmute. The helper reads MLX_ASR_API_KEY or the local ASR project's local-key.txt in memory. Never print the key.
- Use a fresh short sentence to investigate a likely recognition error. Report inconclusive results if the microphone, ambient sound or recognition is unreliable. A match verifies the words reached the microphone. In listen mode verify the provider separately if relevant. A transcript alone cannot establish provider, sound quality, or whether a person heard it.
