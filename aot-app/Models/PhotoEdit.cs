using System.Text.Json.Serialization;

namespace PhotoLibrary.Models;

/// <summary>A crop region in normalized (0..1) coordinates of the source image.</summary>
public sealed class NormRect
{
    public double X { get; set; }
    public double Y { get; set; }
    public double Width { get; set; }
    public double Height { get; set; }
    public string? Preset { get; set; }
}

/// <summary>A point in normalized (0..1) image coordinates.</summary>
public sealed class NormPoint
{
    public double X { get; set; }
    public double Y { get; set; }
}

/// <summary>An inpainting brush stroke. Radius is relative to image width.</summary>
public sealed class BrushStroke
{
    public double Radius { get; set; }
    public List<NormPoint> Points { get; set; } = new();
}

/// <summary>
/// Non-destructive edit recipe for one photo. The original file is never modified;
/// AI outputs are written to app data and referenced by path.
/// </summary>
public sealed class PhotoEdit
{
    public NormRect? Crop { get; set; }

    /// <summary>Output of the latest AI operation (background removal or inpainting). Null shows the original.</summary>
    public string? DerivedPath { get; set; }

    public List<BrushStroke> Strokes { get; set; } = new();

    [JsonIgnore]
    public bool IsEmpty => Crop is null && DerivedPath is null && Strokes.Count == 0;
}
