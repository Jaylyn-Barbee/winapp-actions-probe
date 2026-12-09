using System.Text.Json.Serialization;

namespace PhotoLibrary.Serialization;

public sealed class LibraryData
{
    public int Version { get; set; } = 1;

    public List<FolderRecord> Folders { get; set; } = new();

    public List<PhotoRecord> Photos { get; set; } = new();
}

public sealed class FolderRecord
{
    public string Path { get; set; } = string.Empty;
}

public sealed class PhotoRecord
{
    public string Path { get; set; } = string.Empty;

    public List<string> Tags { get; set; } = new();

    public Models.PhotoEdit Edit { get; set; } = new();
}

[JsonSourceGenerationOptions(
    WriteIndented = true,
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(LibraryData))]
internal sealed partial class AppJsonContext : JsonSerializerContext
{
}
