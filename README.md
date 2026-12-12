<div align="center">

<img src="site/icon.png" alt="SavedDrive icon" width="112" height="112">

# SavedDrive

### Unlimited cloud storage for your Mac. Free.

A folder in Finder whose files live in your Telegram **Saved Messages**.<br>
No storage plan to buy. Free and open source.

[![Latest release](https://img.shields.io/github/v/release/kaunainkaisarwani/SavedDrive?style=flat-square&color=0a5ce0&label=release)](https://github.com/kaunainkaisarwani/SavedDrive/releases/latest)
[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-0a5ce0?style=flat-square&logo=apple&logoColor=white)](#install)
[![Apple silicon](https://img.shields.io/badge/Apple%20silicon-M1%20or%20newer-0a5ce0?style=flat-square)](#install)
[![MIT license](https://img.shields.io/badge/license-MIT-0a5ce0?style=flat-square)](LICENSE)

[**Install**](#install) · [Website](https://home.saveddrive.workers.dev) · [How it works](#how-it-works) · [Where your files go](#where-your-files-go) · [Questions](#questions) · [Build from source](#build-from-source)

<br>

<img src="docs/demo.gif" alt="Demo: a file dropped into the SavedDrive folder in Finder on a Mac shows up in Telegram's Saved Messages on a phone. Renaming and moving it on the Mac updates the message too." width="100%">

</div>

<br>

Drop a file into the **SavedDrive** folder in Finder and it's uploaded to your Saved Messages. Open it on any Mac with SavedDrive, or in Telegram on your phone. Files download only when you open them, like iCloud Drive, Dropbox or Google Drive, so the folder doesn't fill your Mac either.

> [!NOTE]
> SavedDrive uses the Telegram API. It is not an official Telegram app and is not affiliated with Telegram.

## More room than any free plan

| Free plan | Storage |
|---|---|
| Dropbox Basic | 2 GB |
| iCloud | 5 GB |
| Google Account | 15 GB |
| **SavedDrive**, with your Telegram Saved Messages | **No limit** (up to 2 GB per file) |

Telegram doesn't cap how many files you keep in Saved Messages. Its [FAQ](https://telegram.org/faq) says you can share "an unlimited number of photos, videos and files" of up to 2 GB each, or 4 GB with Telegram Premium. SavedDrive puts all of them in Finder.

<sub>Free plans as listed by Dropbox, Apple and Google in December 2026.</sub>

## Features

<table>
<tr>
<td width="33%" valign="top">

**♾️ Unlimited storage**<br>
Keep as many files as you like. Each file can be up to 2 GB, or 4 GB with Premium.

</td>
<td width="33%" valign="top">

**☁️ Doesn't fill your Mac**<br>
Files download only when you open them, and ones you haven't opened for a month go back to the cloud by themselves.

</td>
<td width="33%" valign="top">

**📂 Works in every app**<br>
A real Finder folder: open and save from any app, Quick Look, drag and drop.

</td>
</tr>
<tr>
<td valign="top">

**📱 On your phone too**<br>
Everything is in Saved Messages, so Telegram on your phone has it all.

</td>
<td valign="top">

**🔒 No servers, no tracking**<br>
SavedDrive talks to Telegram straight from your Mac, plus a daily update check with GitHub. No account, no analytics.

</td>
<td valign="top">

**🛠️ Free and open source**<br>
MIT licensed. Read every line, or build it yourself without Xcode.

</td>
</tr>
</table>

## Install

Needs an **Apple silicon Mac** (M1 or newer) and **macOS 13 Ventura** or newer.

**Easiest: one command.** Open **Terminal** (in Applications → Utilities), paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/kaunainkaisarwani/SavedDrive/main/install.sh | bash
```

It downloads the [latest release](https://github.com/kaunainkaisarwani/SavedDrive/releases/latest), checks that the download is complete and undamaged, installs SavedDrive in Applications and opens it. After that, SavedDrive updates itself from its menu bar icon (running the same line again works too). You can [read the script](install.sh) first: it's short.

<details>
<summary><b>Or download it yourself</b></summary>
<br>

Get `SavedDrive.zip` from [Releases](https://github.com/kaunainkaisarwani/SavedDrive/releases/latest), unzip it and move **SavedDrive** to Applications. The first time you open it, macOS blocks it, because it isn't signed with a paid Apple developer account: go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to SavedDrive. You only do this once. (The Terminal command avoids this step: macOS only adds it for files downloaded with a web browser.)

</details>

Then SavedDrive's window walks you through two one-time steps:

1. **Turn on the folder.** macOS asks you to allow every new cloud folder once, Dropbox and Google Drive included. In **System Settings → General → Login Items & Extensions**, open **File Providers** and turn on **SavedDrive**. The window has a button that opens this page.
2. **Log in to Telegram.** Scan the QR code with Telegram on your phone (**Settings → Devices → Link Desktop Device**), or log in with your phone number and the code Telegram sends you.

That's it. SavedDrive lives in the menu bar, opens at login and keeps the folder up to date. You stay logged in through restarts and updates.

**Updates.** When there's a new version, the menu bar icon gets a dot and macOS shows a notification. Choose **Update to SavedDrive …** from the menu bar icon: SavedDrive downloads it from GitHub, checks it the same way the installer does, and restarts. You stay logged in. **Check for Updates…** in the same menu checks straight away.

The folder shows up in the Finder sidebar under **Locations**. Drag it into **Favourites** if you want it there.

## How it works

```mermaid
flowchart LR
    F["Finder and every app"] <--> X["SavedDrive<br>Finder extension"]
    A["SavedDrive<br>menu bar app"] -- "login and status" --> X
    X <--> T["TDLib<br>Telegram's own library"]
    T <--> S[("Your Telegram<br>Saved Messages")]
```

SavedDrive is a macOS **File Provider**, the same system iCloud Drive, Dropbox and Google Drive use. The Finder extension holds your Telegram session and turns every file operation into a message operation. The menu bar app only handles setup and login.

## Where your files go

Every file and folder is one message in your Saved Messages:

| In Finder | In Saved Messages |
|---|---|
| 📄 a file | the file, captioned with its name and `#sdrive p<folder id>` |
| 📁 a folder | a text message `📁 <name>` with `#sdrive p<folder id>` |

- Renaming or moving something only edits its caption, so it's quick even for big folders.
- Deleting a file in Finder deletes its message from Saved Messages. Finder warns you first, because there is no Bin: it can't be undone.
- Messages without the `#sdrive` tag (your own notes, photos and links) are never touched and don't show up in the folder.
- Tap `#sdrive` in Telegram to see all your SavedDrive files.

**Adding files from your phone.** In Telegram, send a photo, video or file to Saved Messages and end the caption with `#sdrive`. It shows up in the SavedDrive folder on your Mac:

| Caption | Name on your Mac |
|---|---|
| `#sdrive` | the file's own name (a photo gets one like `Photo 2026-12-13 at 03.10.22.jpg`) |
| `Holiday #sdrive` | `Holiday.jpg`: your name, plus the file's extension if you leave it off |

## Good to know

- **File size:** up to 2 GB per file, or 4 GB with Telegram Premium. Telegram may also slow down transfers for accounts without Premium.
- **Empty files** aren't uploaded until they have content, because Telegram can't store empty files.
- **Packages** (for example `.app` bundles, or Pages and Keynote files that are folders inside) aren't uploaded. Zip them first.
- **Lots of tiny files** (code folders, photo libraries) sync slowly, because Telegram limits how fast messages can be sent. SavedDrive is best for documents, photos and videos.
- **Old downloads go back to the cloud by themselves.** Files you haven't opened for a month become cloud-only again, as with **Remove Download**: they stay in Telegram and download again when you open them. Choose 1 week or 3 months, or turn it off, in the SavedDrive window. macOS also does this when your Mac runs low on space.
- **Changes made on your phone** show up within 5 minutes while SavedDrive is running, or straight away with **Check for Changes Now** in the menu bar. While a big file is uploading into a folder, macOS shows changes from elsewhere in that folder once the upload finishes.
- **Keep using your Telegram account.** Telegram deletes accounts that stay inactive for a long time, and you choose how long in Telegram's **Privacy and Security** settings.

## Privacy and security

- Saved Messages are Telegram cloud chats. They are encrypted between you and Telegram's servers, but they are **not end-to-end encrypted**.
- SavedDrive talks to Telegram, and once a day asks GitHub whether there's a newer version. That request carries nothing but SavedDrive's version number; turn it off with **Check for updates automatically** in the SavedDrive window. There are no analytics and no SavedDrive servers.
- Your Telegram login session is stored on your Mac in the Finder extension's private app folder, which macOS protects from other apps.
- **Log Out** in SavedDrive ends the session and removes the downloaded copies from your Mac. Your files stay in Saved Messages.

## Uninstall

Choose **Remove Folder and Quit…** from the SavedDrive menu bar icon. It logs out, removes the folder from Finder and deletes the downloaded copies. Then delete SavedDrive from Applications. Your files stay in Saved Messages.

## Questions

<details>
<summary><b>Is the storage really unlimited?</b></summary>
<br>

Telegram doesn't cap how many files you keep. Its FAQ says you can share an unlimited number of photos, videos and files of up to 2 GB each (4 GB with Telegram Premium). Each single file has that size limit, and Telegram sets these rules.

</details>

<details>
<summary><b>Is it really free?</b></summary>
<br>

Yes. SavedDrive is free and open source, Telegram doesn't charge for Saved Messages, and there's no storage plan to buy.

</details>

<details>
<summary><b>Is this allowed by Telegram?</b></summary>
<br>

SavedDrive uses Telegram's official API and follows its API Terms of Service. It isn't made by Telegram or affiliated with it.

</details>

<details>
<summary><b>Can anyone else see my files?</b></summary>
<br>

There's no SavedDrive server: the app talks straight to Telegram from your Mac, and its code is public. Your files are as private as your Saved Messages: encrypted between your Mac and Telegram, but not end-to-end.

</details>

<details>
<summary><b>Why does macOS ask me to turn on the folder?</b></summary>
<br>

macOS asks you to approve every new cloud folder once, Dropbox and Google Drive included. Apps are not allowed to do it for you.

</details>

<details>
<summary><b>Why Terminal, or “Open Anyway”?</b></summary>
<br>

SavedDrive isn't signed with a paid Apple developer account, so macOS warns about it once when it's downloaded in a browser. The Terminal installer avoids that warning, because macOS only adds it to browser downloads.

</details>

<details>
<summary><b>Can I add files from my phone?</b></summary>
<br>

Yes. In Telegram, send a photo, video or file to your Saved Messages and end the caption with `#sdrive`. It appears in the SavedDrive folder on your Mac within a few minutes, or straight away with **Check for Changes Now** in the menu bar. Write a name before the tag, like `Holiday #sdrive`, to choose what it's called.

</details>

<details>
<summary><b>Does it work on Windows, Linux, iPhone or Intel Macs?</b></summary>
<br>

Not right now. It needs an Apple silicon Mac (M1 or newer) with macOS 13 Ventura or newer. On your phone, your files are in Telegram's Saved Messages.

</details>

## Build from source

You don't need Xcode or a paid Apple account, only Apple's free Command Line Tools and CMake.

```bash
xcode-select --install          # Apple's Command Line Tools, if you don't have them
brew install cmake
./scripts/build-deps.sh         # builds OpenSSL and TDLib into vendor/ (slow the first time; JOBS=4 to speed up)
cp .env.example .env            # then put your Telegram app ID in .env (see below)
./scripts/test.sh               # storage model tests
./scripts/build-and-install.sh  # builds, installs to /Applications and opens SavedDrive
```

`./scripts/package.sh` makes the release files in `build/release/`: `SavedDrive.zip` (the name `install.sh` downloads) and a copy named by version, each with a `.sha256` checksum. Attach all four to the GitHub release.

**Telegram app ID.** Every Telegram app needs its own app ID. Log in at [my.telegram.org](https://my.telegram.org), open **API development tools**, create an app, and put the **api_id** and **api_hash** in `.env`. Builds from this repo's Releases already include one.

<details>
<summary><b>Project layout</b></summary>
<br>

| Path | What it is |
|---|---|
| `Sources/App` | The menu bar app and setup window (SwiftUI) |
| `Sources/Extension` | The Finder extension: the Telegram session (TDLib), the folder index and all file operations |
| `Sources/Extension/DriveModel.swift` | How files and folders are written into Saved Messages; tested by `Tests/main.swift` |
| `Sources/Shared` | Names and the login channel shared by the app and the extension |
| `scripts/` | Build, test, package and install-from-source scripts |
| `install.sh` | The one-command installer: downloads and installs the latest release |
| `site/` | The website, deployed to Cloudflare with `wrangler.jsonc` |
| `docs/` | Pictures for this page |

The extension owns the Telegram session. The app drives the login through a restricted File Provider service that only the app can reach. macOS stops the extension when it's idle; the app wakes it every 5 minutes to check for changes made elsewhere.

</details>

<details>
<summary><b>Website</b></summary>
<br>

The website, [home.saveddrive.workers.dev](https://home.saveddrive.workers.dev), is the static page in `site/` (no build step). Preview it with `python3 -m http.server 8787 --directory site`, and publish it free on Cloudflare with `npx wrangler deploy`. `site/_headers` adds security headers, and `scripts/make-og.swift` redraws `site/og.png`, the picture shown when the link is shared.

</details>

<details>
<summary><b>Logs</b></summary>
<br>

```bash
/usr/bin/log stream --predicate 'subsystem == "io.github.saveddrive"' --info
```

The logs hold states, counts, sizes and timings. They don't include file names or message text.

</details>

## License

MIT. See [LICENSE](LICENSE).
