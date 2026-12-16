<img src="design/logo.png" width="96" alt="Meetscribe logo">

# meetscribe

Records a call on this Mac, then writes a transcript and a summary. Audio, transcription, and summary all stay on the machine.

Requires macOS 26.4 or later on Apple silicon with Apple Intelligence turned on.

## App

```sh
scripts/install-app.sh
```

This builds `Meetscribe.app`, installs it to `~/Applications`, and opens it. A glass capsule appears to the right of the notch, or in the middle of the menu bar on a screen without one.

- Click the circle to start. Click the red button to stop. Notes are then written in the background, and you can start the next meeting meanwhile.
- While recording, the speaker icon fills with call audio and the microphone icon fills with your voice. An orange speaker means no call audio has been heard in the first 20 seconds. An orange microphone means your side is not being recorded.
- **Open notes** appears when the notes are ready. It opens them in a reading window you can search and copy from.
- The arrow opens a menu with recent meetings, the microphone and meeting language settings, Open at Login, and Quit. A meeting marked "finish notes" was interrupted. Click it to write its notes from the saved audio.

The icon source is `design/Meetscribe.icon`, which opens in Icon Composer. Building the app needs Xcode to compile it.

The app needs its own Screen & System Audio Recording and Microphone permission, separate from Terminal's. Quitting while recording saves the audio.

## Languages

Choose the language under **Meeting Language** in the menu. It applies when a recording ends, so you can still change it during the meeting. The first use of a language downloads its speech model.

| Choice | Notes |
|---|---|
| English | Transcript and summary. US and Indian accents use the same setting. |
| Hindi, Gujarati | Transcript only. The on-device model invented dates and amounts when it summarized these in testing. |
| Multiple Languages (India) | Transcript and summary for speech that mixes English with Indian languages. The summary carries a caution about task owners, numbers, and dates. |

Transcripts of Indian languages come out in Latin letters, such as "launch ki tarikh". For a meeting held in English, use English. The mixed setting changed about 9% of the words in an English test meeting.

To redo a meeting in another language, run `meetscribe process ~/Meetings/<folder> --locale hi-IN`.

## Command line

```sh
swift build -c release
```

The binary is `.build/release/meetscribe`.

Run it from the built-in Terminal app. For the command line, macOS grants recording permission to the terminal app.

```sh
.build/release/meetscribe selftest   # once, before the first meeting
.build/release/meetscribe record     # at the start of a meeting, Ctrl-C at the end
```

`selftest` plays one sentence, records it, and prints PASS or FAIL for system audio and for the microphone. The first run triggers two permission prompts. After you allow Screen & System Audio Recording, quit and reopen Terminal.

`record` shows a level meter for each side while it runs. On Ctrl-C it transcribes, summarizes, and opens `notes.md`.

Each meeting gets a folder in `~/Meetings`:

| File | Contents |
|---|---|
| `others.caf` | Everything the Mac played, which is the other participants |
| `me.caf` | Your microphone |
| `notes.md` | Summary, then the full transcript |

The audio is written continuously, so a crash or a closed terminal window keeps what was recorded. Rebuild the notes from the audio with:

```sh
.build/release/meetscribe process ~/Meetings/<folder>
```

`process` also accepts a single audio file.

## Options

| Option | Effect |
|---|---|
| `--name <name>` | Your name in the notes. Default is your macOS first name. |
| `--locale <id>` | Meeting language, such as `en-US`, `hi-IN`, `gu-IN`, or `mul-IN`. Default is `en-US`. |
| `--out <folder>` | Where meeting folders go. Default is `~/Meetings`. |
| `--no-mic` | Record system audio only. |

## Limits

- Wear headphones. On speakers the microphone picks up the other participants and their words appear twice.
- The transcript has two labels, you and "Others". It cannot tell the other participants apart.
- The microphone records even when you are muted in the call.
- The summary model reads about 10 minutes of talk at a time. It sometimes records a decision nobody made, so check decisions against the transcript. Each item carries the start time of the part it came from.
- Input devices with three or more channels record an empty microphone track. The built-in microphone and ordinary headsets work.
- Audio uses about 230 MB per hour.

## Test

```sh
swift test
```
