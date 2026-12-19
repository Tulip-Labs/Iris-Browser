# Privacy

Iris is a browser made by Tulipan Labs. This page says what it does with your data.

**Iris collects nothing.** There is no account, no telemetry, no analytics and no crash
reporting. Nothing about you or your browsing is sent to Tulipan Labs or to anyone on its
behalf. Tulipan Labs runs no servers for Iris.

## What stays on your device

- Iris's own store (one SQLite file in its data folder, readable by you alone) keeps your
  containers, the sites where Shields are off, your history and the tabs to open again.
- The engine (iris-engine, Falkon's engine) keeps cookies, sign-ins, storage, cache and the
  passwords you choose to save. Each container keeps its own, apart from the others.
- **Private** and **temporary** containers keep nothing on disk: their cookies, storage and
  cache live in memory and go when their last tab closes. Pages in the private container are
  not added to history.
- Files you download go to your Downloads folder.

## What goes out, and to whom

- **The sites you open** receive what any browser sends them. Their own policies apply.
- **Google**, when you search: what you type in the address bar goes to Google's AI Mode,
  unless you pick another engine in the menu (Google, DuckDuckGo, Brave Search, Startpage).
- **GitHub**, once after Iris starts: the list of Iris's releases, to tell you about updates.
  The request carries nothing about you beyond your network address.
- **Filter lists** for Shields: uBlock Origin's lists from its mirror
  (ublockorigin.github.io) every four days, and EasyList and EasyPrivacy from easylist.to,
  which Falkon's AdBlock updates on its own schedule.
- **The engine** is Qt WebEngine (Chromium). Iris turns on no Google service in it: no
  sync, no Safe Browsing pings, no crash reporter. Widevine (DRM) is not shipped.

## Contact

Open an issue at https://github.com/Tulip-Labs/Iris-Browser/issues
