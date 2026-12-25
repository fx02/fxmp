# Butterchurn

The MilkDrop visualizer for WebGL, used by the Visualization view on Windows and
Android (`ui/visual.mjs`). The files are the published npm packages' own, unchanged;
nothing is loaded from the network.

| File | From | Licence |
| --- | --- | --- |
| `butterchurn.min.js` | butterchurn 2.6.7, `lib/butterchurn.min.js` | MIT, `LICENSE.butterchurn` |
| `butterchurnPresets.min.js` | butterchurn-presets 2.4.7, `lib/butterchurnPresets.min.js` (100 presets) | MIT, `LICENSE.butterchurn-presets` |
| `clouds2.jpg` | the image inside `butterchurn.min.js` | MIT, as above |

The presets are conversions of MilkDrop presets by many authors, named in each
preset's title. The package is published as MIT as a whole and states no licence per
preset.

`clouds2.jpg` is a file of its own because the page's CSP allows no `data:` images:
Butterchurn's own copy is blocked, and `visual.mjs` hands it this one.

SHA-256:

    4e67421bc18d48fac4a6ff4e69e2778f770737fbdd4e323438da154085b4818d  butterchurn.min.js
    136c746836aef6dff8a1f6a93ede48c7bbe4da27d2f44de6b59ebc56ffefca10  butterchurnPresets.min.js
