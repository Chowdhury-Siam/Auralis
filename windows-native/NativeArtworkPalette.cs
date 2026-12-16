using System.Text.Json;
using Jint;
using Windows.Graphics.Imaging;

namespace Auralis.Standalone;

internal static class NativeArtworkPalette
{
    internal static async Task<Dictionary<string,uint>?> FromArtwork(byte[] bytes)
    {
        try
        {
            using var stream = new MemoryStream(bytes);
            using var input = stream.AsRandomAccessStream();
            var decoder = await BitmapDecoder.CreateAsync(input);
            double scale = 96.0 / Math.Max(decoder.PixelWidth, decoder.PixelHeight);
            var transform = new BitmapTransform {
                ScaledWidth = (uint)Math.Max(1, Math.Round(decoder.PixelWidth*scale)),
                ScaledHeight = (uint)Math.Max(1, Math.Round(decoder.PixelHeight*scale))
            };
            var data = await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight,
                transform, ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.ColorManageToSRgb);
            var bgra = data.DetachPixelData();
            var pixels = new List<uint>(bgra.Length/4);
            for (int i = 0; i+3 < bgra.Length; i += 4)
                if (bgra[i+3] == 255)
                    pixels.Add(0xff000000u | ((uint)bgra[i+2] << 16) | ((uint)bgra[i+1] << 8) | bgra[i]);
            return await Task.Run(() => Calculate(pixels));
        }
        catch { return null; }
    }

    internal static Dictionary<string,uint>? Calculate(IReadOnlyList<uint> pixels)
    {
        try
        {
            var source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory,"ui-color","palette.js"));
            var engine = new Engine(options => options.TimeoutInterval(TimeSpan.FromSeconds(8)));
            engine.Execute(source);
            return JsonSerializer.Deserialize<Dictionary<string,uint>>(
                engine.Invoke("auralisPalette", JsonSerializer.Serialize(pixels)).AsString());
        }
        catch { return null; }
    }
}
