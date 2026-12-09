using Microsoft.Windows.AI;
using Microsoft.Windows.AI.Imaging;
using Windows.Graphics;
using Windows.Graphics.Imaging;
using PhotoLibrary.Models;

namespace PhotoLibrary.Services;

public readonly record struct AiResult(bool Succeeded, string Message);

/// <summary>
/// On-device Windows AI operations. Each operation checks readiness at runtime and returns a
/// descriptive failure instead of falling back to any cloud service.
/// </summary>
public static class WindowsAiService
{
    public static string Describe(AIFeatureReadyState state) => state switch
    {
        AIFeatureReadyState.Ready => "Ready",
        AIFeatureReadyState.NotReady => "Model not yet prepared on this device",
        AIFeatureReadyState.CapabilityMissing => "Required Windows AI capability is missing",
        AIFeatureReadyState.DisabledByUser => "Disabled in Windows settings",
        AIFeatureReadyState.NotCompatibleWithSystemHardware => "Requires hardware this device does not have (NPU)",
        AIFeatureReadyState.NotSupportedOnCurrentSystem => "Not supported on this version of Windows",
        AIFeatureReadyState.OSUpdateNeeded => "A Windows update is required",
        _ => "Unavailable",
    };

    public static bool IsReady(AIFeatureReadyState state) => state == AIFeatureReadyState.Ready;

    public static AIFeatureReadyState BackgroundRemovalState() => ImageObjectExtractor.GetReadyState();

    public static AIFeatureReadyState InpaintingState() => ImageObjectRemover.GetReadyState();

    public static async Task<AiResult> RemoveBackgroundAsync(string sourcePath, string outputPath)
    {
        var state = BackgroundRemovalState();
        if (!IsReady(state))
        {
            if (state != AIFeatureReadyState.NotReady)
            {
                return new AiResult(false, $"Background removal unavailable: {Describe(state)}.");
            }

            await ImageObjectExtractor.EnsureReadyAsync();
        }

        using var source = await ImageLoader.LoadPremultipliedAsync(sourcePath);
        int width = source.PixelWidth;
        int height = source.PixelHeight;

        using var extractor = await ImageObjectExtractor.CreateWithSoftwareBitmapAsync(source);

        // Hint: the central region is assumed to contain the subject.
        var hintRect = new RectInt32(width / 10, height / 10, width * 8 / 10, height * 8 / 10);
        var hint = new ImageObjectExtractorHint(
            new List<RectInt32> { hintRect },
            new List<PointInt32>(),
            new List<PointInt32>());

        using var maskBitmap = extractor.GetSoftwareBitmapObjectMask(hint);
        var mask = SampleMask(maskBitmap, width, height);

        var pixels = ImageLoader.ReadPixels(source);
        for (int i = 0; i < mask.Length; i++)
        {
            int p = i * 4;
            byte alpha = mask[i];
            // Premultiplied colour scaled by the new alpha.
            pixels[p] = (byte)(pixels[p] * alpha / 255);
            pixels[p + 1] = (byte)(pixels[p + 1] * alpha / 255);
            pixels[p + 2] = (byte)(pixels[p + 2] * alpha / 255);
            pixels[p + 3] = alpha;
        }

        using var result = ImageLoader.CreateBitmap(pixels, width, height);
        await ImageLoader.SavePngAsync(result, outputPath);
        return new AiResult(true, "Background removed.");
    }

    public static async Task<AiResult> InpaintAsync(string sourcePath, string outputPath, IReadOnlyList<BrushStroke> strokes)
    {
        var state = InpaintingState();
        if (!IsReady(state))
        {
            if (state != AIFeatureReadyState.NotReady)
            {
                return new AiResult(false, $"Inpainting unavailable: {Describe(state)}.");
            }

            await ImageObjectRemover.EnsureReadyAsync();
        }

        using var source = await ImageLoader.LoadPremultipliedAsync(sourcePath);
        int width = source.PixelWidth;
        int height = source.PixelHeight;

        using var mask = ImageLoader.CreateBitmap(BuildMaskPixels(width, height, strokes), width, height);
        using var remover = await ImageObjectRemover.CreateAsync();
        using var result = remover.RemoveFromSoftwareBitmap(source, mask);
        await ImageLoader.SavePngAsync(result, outputPath);
        return new AiResult(true, "Inpainting complete.");
    }

    /// <summary>White opaque pixels mark areas to fill; everything else is opaque black.</summary>
    public static byte[] BuildMaskPixels(int width, int height, IReadOnlyList<BrushStroke> strokes)
    {
        var pixels = new byte[width * height * 4];
        for (int i = 0; i < pixels.Length; i += 4)
        {
            pixels[i + 3] = 255;
        }

        foreach (var stroke in strokes)
        {
            double radius = Math.Max(1, stroke.Radius * width);
            int r = (int)Math.Ceiling(radius);
            foreach (var point in stroke.Points)
            {
                int cx = (int)(point.X * width);
                int cy = (int)(point.Y * height);
                for (int y = Math.Max(0, cy - r); y <= Math.Min(height - 1, cy + r); y++)
                {
                    for (int x = Math.Max(0, cx - r); x <= Math.Min(width - 1, cx + r); x++)
                    {
                        if ((x - cx) * (x - cx) + (y - cy) * (y - cy) > radius * radius)
                        {
                            continue;
                        }

                        int p = (y * width + x) * 4;
                        pixels[p] = 255;
                        pixels[p + 1] = 255;
                        pixels[p + 2] = 255;
                    }
                }
            }
        }

        return pixels;
    }

    /// <summary>Resamples a mask to the target size (nearest neighbour) and returns per-pixel alpha.</summary>
    private static byte[] SampleMask(SoftwareBitmap mask, int width, int height)
    {
        var converted = mask.BitmapPixelFormat == BitmapPixelFormat.Bgra8
            ? null
            : SoftwareBitmap.Convert(mask, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
        var raw = ImageLoader.ReadPixels(converted ?? mask);
        converted?.Dispose();
        int mw = mask.PixelWidth;
        int mh = mask.PixelHeight;
        var alpha = new byte[width * height];
        for (int y = 0; y < height; y++)
        {
            int my = Math.Min(mh - 1, y * mh / height);
            for (int x = 0; x < width; x++)
            {
                int mx = Math.Min(mw - 1, x * mw / width);
                alpha[y * width + x] = raw[(my * mw + mx) * 4 + 2];
            }
        }

        return alpha;
    }
}
