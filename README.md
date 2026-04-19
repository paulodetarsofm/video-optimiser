# Video Optimiser (FFmpeg)

A tool for optimising videos (MP4/MOV/MKV/M4V), reducing their file size without compromising the legibility of text where it appears in slide presentations, for example.

It was designed for "screen content" (slides/screens), but offers features for videos with more action or movement.

- Processes **recursively** (includes subfolders)
- **Does not alter** the original files
- Generates the output in a sibling folder with the suffix **`(optimised)`**
- Maintains the **same folder structure** as the input directory
- Is **resumable**: if you interrupt it (Ctrl+C) or a file fails, simply run it again and it will continue
- Compatible with **macOS’s standard Bash (3.2)** (does not require installing a new Bash)

## Requirements

- macOS
- `ffmpeg` instalado (via Homebrew)

### Install `ffmpeg`

```bash
brew install ffmpeg
```

Check:

```bash
ffmpeg -version
```

## How to use

1. Navigate to the project folder.
2. Run the command below, passing the **ABSOLUTE PATH** to the root directory after `--`:

```bash
npm run process -- "/ABSOLUTE/PATH/TO/INPUT_DIR"
```

### Real-world example (with absolute path)

```bash
npm run process -- "/Volumes/SSD/My/Videos"
```

This will generate:

- Input: `/Volumes/SSD/My/Videos`
- Output: `/Volumes/SSD/My/Videos (optimised)`

And within the output folder, the same folder structure as the original directory will be created.

## Resume — how it works

On the first run, the tool creates the following in the output folder:

- `.optimise-state.tsv` (processing status)
- `.optimise-errors.log` (error log)

When you run it again:

- Files that have already been processed successfully (**status OK**) are **skipped**
- Files that already have an output generated and are **not empty** are also **skipped**
- Files that failed (**status FAIL**) are retried

This allows you to "pick up where you left off" without needing any manual configuration.

## Optional parameters

You can adjust the quality and duration as required:

- `--crf <n>`: quality (default: 21)
  - lower = higher quality / larger file (e.g. 20)
  - higher = smaller file / higher compression (e.g. 22, 23)
- `--preset <name>`: speed/efficiency (default: `fast`)
- `--audio-bitrate <rate>`: audio bitrate (default: 128k)
- `--max-width <px>` / `--max-height <px>`: downscale limit (default: 1920x1080)
  - Important: it **only downscales** if the video is larger than this limit (it does not 'upscale')
- `--dry-run`: shows what it would do, without encoding
- `--no-faststart`: removes `-movflags +faststart` (not recommended)

### Available presets (x265)

You can pass `--preset <name>` with one of the values below:

- `ultrafast`
- `superfast`
- `veryfast`
- `faster`
- `fast` *(recommended default for batch processing)*
- `medium`
- `slow`
- `slower`
- `veryslow`
- `placebo` *(maximum compression, very slow; generally not worth it)*

**Rule of thumb:** the faster the preset, the shorter the processing time and (usually) a slightly larger final file for the same quality.

## Examples

### Reduce the file size further:

```bash
npm run process -- "/Volumes/SSD/My/Videos" --crf 23
```

### Faster / compare presets without editing the script:

```bash
npm run process -- "/Volumes/SSD/My/Videos" --preset medium
```

```bash
npm run process -- "/Volumes/SSD/My/Videos" --preset fast
```

### Even faster:

```bash
npm run process -- "/Volumes/SSD/My/Videos" --preset veryfast
```

## Important notes

- The output is always `.mp4` with HEVC (H.265) and the `hvc1` tag for **compatibility with QuickTime/macOS**.
- This tool was designed for "screen content" (slides/screen). For videos with a lot of action/movement, it may be necessary to use a lower CRF (e.g. 19–20).

## Generated files

In the `(... ) (optimised)` folder:

- `**/*.mp4` — optimised videos (same folder structure)
- `.optimise-state.tsv` — resume control
- `.optimise-errors.log` — errors encountered
