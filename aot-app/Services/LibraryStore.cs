using System.Text.Json;
using PhotoLibrary.Serialization;

namespace PhotoLibrary.Services;

/// <summary>Persists folder references and edit recipes under %LOCALAPPDATA%\PhotoLibrary. Originals are never copied.</summary>
public static class LibraryStore
{
    public static string AppDataDirectory { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PhotoLibrary");

    public static string DerivedDirectory { get; } = Path.Combine(AppDataDirectory, "Derived");

    private static string LibraryFile { get; } = Path.Combine(AppDataDirectory, "library.json");

    public static LibraryData Load()
    {
        try
        {
            if (!File.Exists(LibraryFile))
            {
                return new LibraryData();
            }

            using var stream = File.OpenRead(LibraryFile);
            return JsonSerializer.Deserialize(stream, AppJsonContext.Default.LibraryData) ?? new LibraryData();
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            return new LibraryData();
        }
    }

    public static void Save(LibraryData data)
    {
        Directory.CreateDirectory(AppDataDirectory);
        var temp = LibraryFile + ".tmp";
        using (var stream = File.Create(temp))
        {
            JsonSerializer.Serialize(stream, data, AppJsonContext.Default.LibraryData);
        }

        File.Move(temp, LibraryFile, overwrite: true);
    }
}
