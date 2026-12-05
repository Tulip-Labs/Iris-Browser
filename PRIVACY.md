# Privacy

Iris is a browser made by Tulipan Labs. This page says what it does with your data.

**Iris collects nothing.** There is no account, no telemetry, no analytics and no crash
reporting. Nothing about you or your browsing is sent to Tulipan Labs or to anyone on its
behalf. Tulipan Labs runs no servers for Iris.

## What stays on your device

- Your chats, settings, the open tabs, cookies, sign-ins and cache are kept in your user
  profile. Each container keeps its own cookies, storage and cache, apart from the others.
  Private tabs keep nothing after the last one closes.
- Files you download go to your Downloads folder.

## What goes out, and to whom

- **The sites you open** receive what any browser sends them. Their own policies apply.
- **Google**, when you search: what you typed goes to Google AI Mode, with Iris's short
  instruction to answer from high-quality sources.
- **GitHub**, once a day: Iris asks for the newest release, to tell you about updates. The request carries nothing about you
  beyond your network address.
- **Google, to fetch and update the web engine.** The engine is Chromium, as Chrome for Testing's Stable build, and it is not in the app: the first time Iris starts it downloads it (about 150 MB) from storage.googleapis.com, after asking googlechromelabs.github.io which version is current. Afterwards Iris asks googlechromelabs.github.io at most once a day (and when you ask) whether a newer Stable is out, and downloads it in the background when there is. These requests carry what any download carries (your network address and a user agent that says "Iris" and its version) and nothing about what you browse. Chrome for Testing publishes no checksums: the download is protected by HTTPS to Google's host and Iris says no more than that.
- **The web engine itself** is Chromium, run by Iris with its profile in Iris's own folder. It is Chrome for Testing, Google's build of Chromium for automated testing. Iris has not yet measured everything Chromium may contact on its own (for example its component updater and Safe Browsing lists); Google's privacy terms apply to those, and the first measurement of what it sends is still to be done.
- **The planner** runs on your computer. If you install a model file, Iris runs it locally through llama.cpp; no sentence you type is sent anywhere to be planned.
- **Voice** runs on your computer, if you install it. What the microphone hears is recognised there and kept nowhere (only the text you send enters a chat); Iris's replies are spoken there. The microphone is open only while you hold the mic button, or from a tap until the next tap. Iris itself downloads nothing for voice: you fetch the models once with `tools/voice_models.nim`, which contacts GitHub and download.moonshine.ai when you run it, and never otherwise.

## Contact

Open an issue at https://github.com/Tulip-Labs/Iris-Browser/issues
