# Paired readings in Color Sense

Open **Color Sense → Use a photo pair**. Import the light-off reference and the light-on measurement, or open the pair camera on a device that exposes and confirms torch control. Frame the key and tap **Capture off / on pair**. Select the keycap on the lit frame. Compare the raw, corrected and reference HEX values. Positive ΔL* means lighter than the reference, positive Δa* redder and positive Δb* yellower.

The estimate predicts how the selected region would appear in the reference photo. Use the same saved reference when comparing separate sessions. A fresh light-off reference can itself change color if the room lighting changes. Both photos stay in browser memory. The camera uses decoded video frames with a continuous LED and releases its stream on completion, cancellation or failure.

## Method

The app downsamples each frame to at most 1280 pixels on the long side. Edge directions estimate a small translation between frames. The fit samples matching, locally flat patches outside the selected rectangle and its margin. It discards near-clipped patches and near-duplicate input colors. The nearest eight colors supply median channel gains for dark targets, preserving the black point. Brighter targets use a regularized affine RGB fit. A continuous blend spans maximum RGB channel values 64–112. The selected reference pixels enter only the comparison shown to the user.

Pairs with unsupported motion, insufficient surrounding colors, conflicting shadow gains or out-of-range estimates keep an explicitly labeled uncorrected reading. Reflective surfaces and a narrow beam can illuminate the target differently from its neighbors despite these checks. This path operates on rendered RGB. The device-specific RAW/XYZ and xy research models require different inputs.

## Offline results

Two photographic sequences of the **same physical keyboard from different viewpoints** in the MIT dataset each supply 25 real light directions. The experiment fixes direction 9 as the reference in each view, selects the flat face of the spacebar before scoring, and replays all 24 other directions. These are changes of flash direction. The dataset provides no measured pair for a handheld external flashlight being switched on.

A second condition adds a simulated warm beam to the reference using each real alternate photograph as the added-light image. The script linearizes rendered sRGB, applies a Gaussian beam centered at the selected key and channel scales of 1.50, 0.84 and 0.36, then re-encodes sRGB. This deliberately exercises both lightening and a red/yellow cast. It does not reproduce a phone image-processing pipeline or establish the material's absolute color. The third condition uses the darkest neutral patch from 24 Middlebury camera models, each under two lamps at four matched exposure settings.

All values below are **median absolute differences from the reference**, on the same accepted samples before and after correction. ΔE76 is the Euclidean distance in D65 Lab. Each comparison runs the browser's actual decode, alignment, region sampling and correction functions.

| Condition | Accepted / attempted | ΔE76 improved | Median ΔE76 | Median abs ΔL* | Median abs Δa* | Median abs Δb* |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Real keyboard, different flash directions | 39 / 48 | 32 / 39 | 2.52 → 1.82 | 1.75 → 1.02 | 0.33 → 0.81 | 1.89 → 0.56 |
| Real keyboard images with simulated warm beam | 36 / 48 | 36 / 36 | 15.72 → 6.78 | 11.30 → 5.00 | 4.84 → 1.49 | 9.72 → 4.08 |
| Real dark chart patch, different lamps | 89 / 96 | 70 / 89 | 2.49 → 1.22 | 0.35 → 0.45 | 0.38 → 0.41 | 2.25 → 0.67 |

Four real keyboard pairs failed alignment. Five further real pairs and twelve simulated pairs lacked sufficient color variation for the affine fit. Seven chart readings had a clipped target channel. In the real keyboard series, seven accepted readings moved farther from their references. The worst remaining real gap was view 2, direction 2, with reference `#413C33`, lit `#7A7A79`, estimate `#635B50` and ΔE76 13.62. In the simulated warm-beam series, the median signed differences after correction were **+5.00 L***, **+1.49 a*** and **+4.08 b***. A lighter, warmer residual remains. [All readings and refusals](validation/paired-color.csv)

### Reproduce

Use the JPEG archives for MIT scenes `elm_1floor_study1` and `elm_1floor_study2` and Middlebury's smoothed `checker24s-RAW-JPG.zip`. Extract the two MIT scene directories under one data directory. The optional second path names the extracted `checker24s` directory. Once dependencies, Chromium and data are available, evaluation needs only the loopback interface.

```sh
npm ci
npx playwright install chromium
node scripts/check-keyboard-pairs.mjs /path/to/mit-scenes /path/to/checker24s > paired-results.jsonl
```

MIT images are from Murmann, Gharbi, Aittala and Durand, *A Dataset of Multi-Illumination Images in the Wild*, ICCV 2019, under CC BY. [Dataset](https://projects.csail.mit.edu/illumination/) · [View 1](https://projects.csail.mit.edu/illumination/databrowser/elm_1floor_study1/index.html) · [View 2](https://projects.csail.mit.edu/illumination/databrowser/elm_1floor_study2/index.html)

Middlebury images are from Chakrabarti, Scharstein and Zickler, *An Empirical Camera Model for Internet Color Vision*, BMVC 2009. [Dataset](https://vision.middlebury.edu/color/data/)

### Classmate phone check

On the PR build, frame a dark key and capture an off/on pair. Record the phone/browser, selected key, reference HEX, light-on HEX, estimate and Lab differences. Switch on the external flashlight, keep it on for the entire second pair, and repeat at the same position. Compare both estimates with the **original** reference and record each pair's own reference. Include any refusal or visible glare. Existing photos can also be imported without camera access. Physical phone testing and comparison against the team's original capture implementation are pending.
