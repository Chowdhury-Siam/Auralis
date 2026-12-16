// The material-color-utilities algorithm used by Flutter ColorScheme.fromImageProvider.
// No media persistence, networking, or playback operations are exposed to this module.
import { Hct, QuantizerCelebi, Score, SchemeTonalSpot, MaterialDynamicColors } from '@material/material-color-utilities';

const roles = [
  'primary','onPrimary','primaryContainer','onPrimaryContainer',
  'primaryFixed','primaryFixedDim','onPrimaryFixed','onPrimaryFixedVariant',
  'secondary','onSecondary','secondaryContainer','onSecondaryContainer',
  'tertiary','onTertiary','tertiaryContainer','onTertiaryContainer',
  'error','onError','errorContainer','onErrorContainer',
  'surface','surfaceDim','surfaceBright','surfaceContainerLowest',
  'surfaceContainerLow','surfaceContainer','surfaceContainerHigh','surfaceContainerHighest',
  'onSurface','onSurfaceVariant','outline','outlineVariant',
  'inverseSurface','inverseOnSurface','inversePrimary','shadow','scrim'
];

globalThis.auralisPalette = (input) => {
  const pixels = JSON.parse(input);
  const fallback = pixels.length === 0;
  const seed = fallback ? 0xffc7b5ff : Score.score(QuantizerCelebi.quantize(pixels,128), {desired:1})[0];
  const scheme = new SchemeTonalSpot(Hct.fromInt(seed),true,0);
  const result = {};
  for (const name of roles) {
    const role = MaterialDynamicColors[name];
    if (role) result[name] = role.getArgb(scheme) >>> 0;
  }
  if (fallback) {
    result.primary = 0xffc7b5ff;
    result.surface = 0xff19171e;
  }
  return JSON.stringify(result);
};
