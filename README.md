<div align="center">

<img src="assets/icon.png" width="128" alt="mdPreviewMini icon">

# mdPreviewMini

**A tiny markdown viewer and editor for macOS that opens instantly.**

[![Release](https://img.shields.io/github/v/release/Dronnn/mdPreviewMini?color=2f7cf6)](https://github.com/Dronnn/mdPreviewMini/releases/latest)
![macOS 12+](https://img.shields.io/badge/macOS-12%2B-1f2430)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%7C%20Intel-1f2430)
![Swift, AppKit](https://img.shields.io/badge/Swift-AppKit-f05138)

### [Download](https://github.com/Dronnn/mdPreviewMini/releases/latest/download/mdPreviewMini.zip)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/dark.png">
  <img src="assets/light.png" alt="The same file while reading and while editing">
</picture>

<p align="center"><sub>The same file: reading on the left, editing on the right</sub></p>

## Why

Opening a heavy code editor just to read a `.md` file is too much. This app does one thing: double-click a file, read it, close it. Need to fix something? Press `Cmd+E` and type.

|  |  |
|:--|:--|
| **Fast** | the window is there in about 0.3 s |
| **Light** | about 36 MB of memory, less than 1 MB on disk |
| **Quiet** | no accounts, no settings, no network access of its own |
| **Native** | pure AppKit, no dependencies, no web view |

<sub>Measured on an Apple silicon Mac with a small document.</sub>

## Features

- **Reading first.** Files open formatted, with all the syntax hidden
- **Live editing.** Type `# ` and the line becomes a heading right away
- **Autosave.** Changes are written to the file as you type, no dialogs
- **Clickable checkboxes.** Tick tasks with the mouse, even while reading
- **Real tables.** Aligned columns, wrapped cells, a proper grid
- **Stays in sync.** If another app changes the file, it is reloaded
- **Light and dark** appearance, follows the system

Headings, bold, italic, strikethrough, inline code, code blocks, quotes, nested lists, tasks, tables, links and rules are supported. Images are shown as their captions.

## Shortcuts

| Keys | Action |
|:--|:--|
| `Cmd+E` | switch between reading and editing |
| `Esc` | back to reading |
| `Cmd+F` | find |
| `Cmd+O` | open a file |
| `Cmd+W` | close, the app quits with the last window |

## Install

1. [Download the zip](https://github.com/Dronnn/mdPreviewMini/releases/latest/download/mdPreviewMini.zip) and unzip it
2. Move `mdPreviewMini.app` to Applications

The app is signed and notarized by Apple.

To open every `.md` file with it: select one in Finder, press `Cmd+I`, choose mdPreviewMini under **Open with** and click **Change All**.

## Build

Open `mdPreviewMini.xcodeproj` in Xcode 27 and run. There is nothing to install.

## License

[MIT](LICENSE), Andrew Maier
