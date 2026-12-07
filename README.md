# KeepingYouAwake

KeepingYouAwake is a small menu bar utility for macOS *(Version 10.13 and newer)* that can prevent your Mac from entering sleep mode for a predefined duration or as long as it is activated.

https://keepingyouawake.app/

## Installation

**[Download the latest version here.](https://github.com/newmarcel/KeepingYouAwake/releases/latest)**

or install it via [cask](http://caskroom.github.io/): `brew install --cask keepingyouawake`.

<img src="./Extras/Screenshot@2x.jpg" width="500" />

## How does it work?

For ordinary activations, KeepingYouAwake uses Apple's `caffeinate` command line utility. All current versions of macOS ship with this tool by default. You can read the manual page [here](https://web.archive.org/web/20140604153141/https://developer.apple.com/library/mac/documentation/Darwin/Reference/ManPages/man8/caffeinate.8.html).

### Does it work on a MacBook with a closed lid?

Ordinary activations do not prevent sleep when the lid closes. On MacBooks running macOS 13 or later, the Direct build offers an optional closed-lid mode. The App Store build does not include this option.

## Keep awake with the lid closed

Closed-lid mode disables system sleep for **the whole Mac**, including other signed-in accounts. Avoid changing the system sleep setting with another utility during a session: macOS does not identify who changed it.

Install the Direct app in `/Applications`. In **Settings › Advanced**, select **Keep awake with the lid closed** and confirm. If macOS requests administrator approval, allow KeepingYouAwake to run in the background under **Login Items** in System Settings. Then return to Advanced settings and select the option again. Approval alone does not turn it on.

During an activation, wait for **Staying awake with the lid closed** in the menu before closing the lid. If the helper cannot confirm protection, the app can still prevent idle sleep while the lid is open.

If sleep was already disabled when the first closed-lid session started, the helper leaves the setting alone. Otherwise it restores sleep after the last closed-lid session ends, even if the sessions belong to different accounts. End closed-lid sessions in every account before revoking approval or removing the app.

If the app cannot reach an approved helper after an update, deactivate KeepingYouAwake in every account first. Choose **Reinstall Background Service…** in the menu. This restarts the service for the whole Mac. Approve it again if macOS asks, then start a new activation.

## Is this dangerous?

An awake MacBook can build up heat, especially with the lid closed. Keep it on a hard, well-ventilated surface. End the activation and make sure the Mac is asleep or shut down before putting it in a bag.

## Inspired by Caffeine

*KeepingYouAwake* is inspired by *[Caffeine](https://web.archive.org/web/20240625031548/https://www.lightheadsw.com/caffeine/)* from *Lighthead Software*. I used it for many years, but sadly it hasn't been updated in a while. Eventually in 2014 I decided to build a replacement for myself that was optimized for macOS Yosemite and used the [`caffeinate`](https://web.archive.org/web/20140604153141/https://developer.apple.com/library/mac/documentation/Darwin/Reference/ManPages/man8/caffeinate.8.html) command line tool under the hood.

## Still using old macOS versions?

- [Version 1.6.8](https://github.com/newmarcel/KeepingYouAwake/releases/tag/1.6.8) is the last release that supports macOS Big Sur and older (11.0, 10.15, 10.14, 10.13)
- [Version 1.6.2](https://github.com/newmarcel/KeepingYouAwake/releases/tag/1.6.2) is the last release that supports macOS Sierra (10.12)
- [Version 1.5.2](https://github.com/newmarcel/KeepingYouAwake/releases/tag/1.5.2) is the last release that supports macOS Yosemite (10.10) and El Capitan (10.11)

## Contribution Guidelines

If you plan to contribute to the project, I recommend taking a look at the [Contribution Guidelines](./CONTRIBUTING.md). These should cover common questions and will be updated over time.

## License

Everything in this project is licensed under the [MIT license](http://opensource.org/licenses/MIT). Provided image assets are also covered by this license.

*Although it's not required please do not redistribute forked versions of the app with the same name and icon. Thanks!*
