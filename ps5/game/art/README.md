# Artwork

| File | What | Origin |
|---|---|---|
| `icon-source-gemini.jpeg` | Source of the package's tile icon (`sce_sys/icon0.png`) | Illustration made with Google Gemini (carries Google's C2PA / SynthID marks) |
| `hero-source-gemini.jpeg` | Store hero (background) picture, 1344×756 | Illustration made with Google Gemini (C2PA / SynthID) |
| `hero-3840x2160.jpg` | The hero at the store's size | `hero-source-gemini.jpeg` upscaled 4× with Real-ESRGAN (`realesrgan-x4plus`, ncnn-vulkan v0.2.5.0, offline), then scaled to 3840×2160 |

None of these contain artwork from Motocross Madness 2. At its first start the app replaces the tile icon
with one drawn from the player's own CD (`src/icon.rs`).
