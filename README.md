# Wide Open

A camera app. Pick a lens, shoot, and each photo develops in the background as if that lens had
taken it. Tap the thumbnail to change the lens, focus or aperture afterwards.

Puts a photo behind a different lens: Depth Pro 2 measures the scene, then a layered,
occlusion-aware renderer applies a thin lens using one five-component circular-separable
convolution.

## Licence limit

`Models/` holds Apple's Depth Pro 2 weights (git-ignored). Their licence allows
non-commercial research only and excludes product development, so this build can't be sold
or put on the App Store. Everything else here is independent of them: the app falls back to
the depth saved in Portrait photos, and another depth model can replace
`DepthEstimator`.

## How it works

1. **Depth** (`Engine/DepthEstimator.swift`): one padded pass over the whole photo, then 16:9
   tiles matched to it by scale and smooth drift. Focal length from EXIF, else the
   field-of-view model (degrees, centre crop).
2. **Edges** (`sharpenDepth`, `refineDepth`): soft depth rims snap to a surface, then a
   photo-guided weighted median. Depths are never blended across an edge.
3. **Layers** (`layerPrep`, push–pull): q = ±log2(1 + blur radius). Each layer keeps its own
   colour, coverage and radius; what is hidden behind nearer things is filled in.
4. **Blur** (`cscH`, `cscV`): five complex Gaussians, fitted in `Bench/fit3.py`. Edge and
   hollow are linear weights on the same five; swirl and oval use xᵀQx, which still separates.
5. **Finish**: recovered highlights, lateral colour, glow, falloff.

## The lenses

Focal length, maximum aperture and format are each lens's real specifications, and the blur
follows from them. The character (swirl, edge, fringing, glow) is set by eye from what each lens
is known for; nothing is measured. The pictures are path traced by `Art/` from simple lathe
shapes. Lens and company names belong to their owners, who have nothing to do with this project.

## How close it gets

`./check.sh` renders a synthetic scene with perfect depth and compares it with a brute-force
ray-traced lens: 36.8 to 43.5 dB PSNR, against 32.1 to 38.8 dB for a one-pass Gaussian blur.
It has not been measured on a phone yet.

## Credits

Circular-separable convolution: Olli Niemitalo, and Kleber Garcia's SIGGRAPH 2017 talk and
[filter generator](https://github.com/kecho/CircularDofFilterGenerator) (MIT), whose published
five-component numbers were one of the starting points for this fit.

## Run

    echo 'DEVELOPMENT_TEAM = <your team>' > Local.xcconfig
    xcodegen generate && open WideOpen.xcodeproj
    scripts/testflight.sh # internal-only build for the owner's own phone
    build/Build/Products/Release/lensart App/Assets.xcassets/Lenses  # redraw lens pictures
    ./check.sh            # optics: CPU vs GPU, flat field, ray-traced ground truth

Needs iOS 27.1 (hinge and fold APIs). The simulator runs depth on the CPU without tiles, so
thin structures look rougher there than on a device.
