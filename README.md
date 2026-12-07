# KeepingYouAwake

KeepingYouAwake is a small menu bar utility for macOS *(Version 10.13 and newer)* that can prevent your Mac from entering sleep mode for a predefined duration or as long as it is activated.

https://keepingyouawake.app/

## Installation

**[Download the latest version here.](https://github.com/newmarcel/KeepingYouAwake/releases/latest)**

or install it via [cask](http://caskroom.github.io/): `brew install --cask keepingyouawake`.

The release and cask above are upstream builds. To build this fork with closed-lid support, select your signing team for the Direct app, its login item, and `KYALidService` in Xcode. Build with the official update feed disabled so updating cannot replace your local build:

```sh
xcodebuild -workspace KeepingYouAwake.xcworkspace -scheme 'KeepingYouAwake (Direct)' KYA_APP_UPDATER_ENABLED=0 build
```

This command builds the app but does not notarize it. To use the helper, sign and notarize the Direct app for distribution and install it in `/Applications` before requesting approval. The helper must be available before login to recover an interrupted session at boot.

<img src="./Extras/Screenshot@2x.jpg" width="500" />

## How does it work?

The app is a small wrapper around Apple's `caffeinate` command line utility. All current versions of macOS ship with this tool by default. You can read the manual page [here](https://web.archive.org/web/20140604153141/https://developer.apple.com/library/mac/documentation/Darwin/Reference/ManPages/man8/caffeinate.8.html).

### Does it work on a MacBook with a closed lid?

Ordinary activations use `caffeinate` and do not prevent sleep when the lid closes. This fork's Direct build has an optional closed-lid mode for MacBooks running macOS 13 or later. The App Store build has no such option.

## Keep awake with the lid closed

Closed-lid mode affects **the whole Mac**, not just the lid or the app that requested it. Do not put an awake MacBook in a bag or leave it on a soft surface. Avoid changing the system sleep setting with another utility during a session: macOS exposes one switch and does not identify who changed it.

In the Direct build, open **Settings › Advanced**, select **Keep awake with the lid closed**, and confirm. If macOS requests approval, open **System Settings › Login Items**, allow KeepingYouAwake to run in the background, then select the option again. Until approval is granted, the checkbox stays off.

During an activation, wait for **Staying awake with the lid closed** in the menu before closing the lid. If the helper cannot confirm protection, the app can still prevent idle sleep while the lid is open.

The helper shares the setting across active sessions. If sleep was already disabled when the first session started, the helper leaves the setting alone. Otherwise it restores sleep after the last session ends. End all closed-lid sessions before revoking the helper's approval or removing the app.

If the app cannot reach an approved helper after an update, deactivate KeepingYouAwake in every account first. Choose **Reinstall Background Service…** in the menu. This restarts the service for the whole Mac. Approve it again if macOS asks, then start a new activation.

### Remove the rule from an older build of this fork

The new helper does not use `sudoers`. If you previously approved the old build, finish its active session and quit it first. Run this command from the account that enabled the feature to remove only that account's old rule:

```sh
sudo rm -i "/private/etc/sudoers.d/keepingyouawake-lid-closed-$(id -u)"
```

If you manually created a differently named rule, review it separately. Removing a rule does not require changing the Mac's current sleep setting.

## Is this dangerous?

This utility will not harm your Mac because it is based on an official command line tool by Apple. **BUT** I cannot guarantee anything, so use this tool **AT YOUR OWN RISK**.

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
