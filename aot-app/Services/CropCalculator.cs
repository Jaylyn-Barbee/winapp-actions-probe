using PhotoLibrary.Models;

namespace PhotoLibrary.Services;

/// <summary>Computes non-destructive crop regions in normalized image coordinates.</summary>
public static class CropCalculator
{
    public static readonly string[] PresetNames = { "Original", "1:1", "4:3", "3:2", "16:9", "4:5", "Suggested" };

    /// <summary>Suggested crop inset (fraction of the maximal region) so it reads as a deliberate tighter frame.</summary>
    private const double SuggestedInset = 0.9;

    /// <summary>Vertical placement bias: 0 = top, 1 = bottom. Slightly above center suits most portraits and landscapes.</summary>
    private const double VerticalBias = 0.35;

    public static NormRect? Compute(string preset, int width, int height)
    {
        if (width <= 0 || height <= 0 || preset == "Original")
        {
            return null;
        }

        if (preset == "Suggested")
        {
            return Suggest(width, height);
        }

        var parts = preset.Split(':');
        if (parts.Length != 2 ||
            !double.TryParse(parts[0], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var a) ||
            !double.TryParse(parts[1], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var b) ||
            a <= 0 || b <= 0)
        {
            return null;
        }

        var rect = Fit(width, height, a / b, 1.0, 0.5);
        rect.Preset = preset;
        return rect;
    }

    /// <summary>
    /// Heuristic suggestion: a 4:3 frame for landscape images or 3:4 for portrait,
    /// inset slightly and biased toward the upper part of the frame.
    /// </summary>
    public static NormRect Suggest(int width, int height)
    {
        bool landscape = width >= height;
        double aspect = landscape ? 4.0 / 3.0 : 3.0 / 4.0;
        var rect = Fit(width, height, aspect, SuggestedInset, VerticalBias);
        rect.Preset = "Suggested";
        return rect;
    }

    private static NormRect Fit(int width, int height, double targetAspect, double scale, double verticalBias)
    {
        double imageAspect = width / (double)height;
        double w, h;
        if (imageAspect > targetAspect)
        {
            h = 1.0;
            w = targetAspect / imageAspect;
        }
        else
        {
            w = 1.0;
            h = imageAspect / targetAspect;
        }

        w *= scale;
        h *= scale;
        return new NormRect
        {
            X = (1 - w) / 2,
            Y = (1 - h) * verticalBias,
            Width = w,
            Height = h,
        };
    }
}
