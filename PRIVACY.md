# Privacy

Iris is a browser made by Tulipan Labs. This page says what it does with your data.

**Iris collects nothing.** There is no account, no telemetry, no analytics and no crash
reporting. Nothing about you or your browsing is sent to Tulipan Labs or to anyone on its
behalf. Tulipan Labs runs no servers for Iris.

## What stays on your device

- `~/.local/share/iris/iris.db` (readable by you alone) keeps your saved pages and their
  tags, your history and the sites where Shields are off.
- `~/.config/iris` keeps your settings and your containers.
- Each persistent container keeps its cookies, sign-ins, storage and cache in its own folder,
  `~/.local/share/iris/containers/<name>`, apart from the others.
- **`@private`** and **`@anon:name`** keep nothing on disk: their cookies, storage and cache
  live in memory and go when their last tab closes. Their pages are not added to history,
  and their favicons are not saved.
- Files you download go to your Downloads folder, never over a file already there.

## What goes out, and to whom

- **The sites you open** receive what any browser sends them. Their own policies apply.
- **Google**, when you search: what you type in the bar goes to Google's AI Mode, unless you
  pick another engine in Settings (Google, DuckDuckGo, Brave Search, Startpage).
- **Filter lists** for Shields, every four days: uBlock Origin's lists from its mirror
  (ublockorigin.github.io), EasyList and EasyPrivacy from easylist.to.
- **The engine** is Chromium (CEF). Iris starts it with sync, background networking,
  component updates, default apps, domain reliability reports, client-side phishing checks,
  hyperlink pings, Autofill's server queries and Optimization Hints turned off. There is no
  Google account in Iris and no crash reporter.

## Contact

Open an issue at https://github.com/Tulip-Labs/Iris-Browser/issues
