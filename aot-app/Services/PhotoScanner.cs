namespace PhotoLibrary.Services;

public sealed class ScanResult
{
    public List<string> Directories { get; } = new();

    public List<string> Images { get; } = new();
}

/// <summary>Recursively enumerates folders and supported image files. Runs on a worker thread; no UI access.</summary>
public static class PhotoScanner
{
    private static readonly HashSet<string> SupportedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".bmp", ".gif", ".tif", ".tiff",
    };

    private static readonly EnumerationOptions Options = new()
    {
        RecurseSubdirectories = true,
        IgnoreInaccessible = true,
        AttributesToSkip = FileAttributes.ReparsePoint,
    };

    public static ScanResult Scan(string root)
    {
        var result = new ScanResult();
        if (!Directory.Exists(root))
        {
            return result;
        }

        result.Directories.AddRange(Directory.EnumerateDirectories(root, "*", Options));
        foreach (var file in Directory.EnumerateFiles(root, "*", Options))
        {
            if (SupportedExtensions.Contains(Path.GetExtension(file)))
            {
                result.Images.Add(file);
            }
        }

        return result;
    }
}
