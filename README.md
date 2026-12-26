# iMusic

A music player for Mac, written in SwiftUI. It plays the music files you own, shows lyrics that follow the song, and keeps your playlists in one place.

![A playlist in iMusic, with Up Next beside it](screenshots/playlist.jpg)

## Features

- **My Music:** drag in music files or whole folders from Finder and play them offline. iMusic keeps its own copy, so your originals are not changed.
- **Lyrics:** lyrics that follow the song when timed lyrics are available, and plain text when they are not.
- **Playlists:** drag songs to add or reorder them, and choose a cover and a sidebar icon.
- **Liked Songs, Recently Played and Most Played:** saved on your Mac.
- **Up Next:** see what plays next, drag to reorder, and repeat one song or all of them.
- **Mini player:** a small floating player that appears when the main window is hidden.
- **Menu bar and media keys:** control the music from the menu bar, Control Center or your keyboard.
- **Crossfade and sleep timer**
- **Automatic updates:** iMusic looks for a new version once a day and installs it when you quit. You can turn this off in Settings.
- **Your look:** light or dark mode, 11 app colors and four window sizes.

![The mini player](screenshots/mini-player.png)

## Install

You need macOS 14 Sonoma or later. Lyrics translation needs macOS 15, and the glass look needs macOS 26.

1. Download the `.dmg` file from the [Releases page](https://github.com/Wissem-Sahli-Engineer/iMusic/releases).
2. Open it and drag **iMusic** onto **Applications**.
3. Open iMusic. The app is not notarized by Apple, so macOS blocks it the first time. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| Space or ⌘P | Play or pause |
| ⌘→ / ⌘← | Next or previous song |
| ⌘↑ / ⌘↓ | Volume up or down |
| ⌘F | Search |
| ⌘L | Show or hide lyrics |
| ⇧⌘L | Like or unlike the song |
| ⌥⌘U | Show or hide Up Next |
| ⌥⌘M | Mini player |
| ⇧⌘N | New playlist |
| ⌘, | Settings |

## Build from source

You need Xcode 27.

1. Clone the repository:

   ```bash
   git clone https://github.com/Wissem-Sahli-Engineer/iMusic.git
   ```

2. Open `iMusic.xcodeproj` in Xcode.
3. Choose **My Mac** as the destination and press ⌘R.

## Online services

iMusic connects to services run by other people: [Jamendo](https://www.jamendo.com), Zade, Deezer search and YouTube for songs, and [LRCLIB](https://lrclib.net) for lyrics. Your search words, or the title and artist of a song, are sent to them. They can change or stop working at any time.

This project is not affiliated with those services or with Apple. Music belongs to its owners, so please follow the law where you live and each service's terms.
