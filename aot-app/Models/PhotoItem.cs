using System.Globalization;
using Microsoft.UI.Xaml.Media.Imaging;

namespace PhotoLibrary.Models;

public sealed class PhotoItem : ObservableObject
{
    private BitmapImage? _thumbnail;
    private string _captureMonth;
    private List<string> _tags = new();

    public PhotoItem(string path, DateTime fallbackDate)
    {
        Path = path;
        FolderPath = System.IO.Path.GetDirectoryName(path) ?? string.Empty;
        ImageType = ToImageType(System.IO.Path.GetExtension(path));
        CaptureDate = fallbackDate;
        _captureMonth = FormatMonth(fallbackDate);
    }

    public string Path { get; }

    public string FileName => System.IO.Path.GetFileName(Path);

    public string FolderPath { get; }

    /// <summary>Image type derived from the file extension, e.g. JPG or PNG.</summary>
    public string ImageType { get; }

    public DateTime CaptureDate { get; private set; }

    /// <summary>True once EXIF capture date has been read (otherwise the file date is used).</summary>
    public bool CaptureFromMetadata { get; set; }

    public string CaptureMonth => _captureMonth;

    public IReadOnlyList<string> Tags => _tags;

    public string TagsText => string.Join(", ", _tags);

    public PhotoEdit Edit { get; set; } = new();

    public BitmapImage? Thumbnail
    {
        get => _thumbnail;
        set => SetProperty(ref _thumbnail, value);
    }

    public void SetCaptureDate(DateTime date, bool fromMetadata)
    {
        CaptureDate = date;
        CaptureFromMetadata = fromMetadata;
        _captureMonth = FormatMonth(date);
        OnPropertyChanged(nameof(CaptureMonth));
    }

    public void SetTags(IEnumerable<string> tags)
    {
        _tags = tags.ToList();
        OnPropertyChanged(nameof(Tags));
        OnPropertyChanged(nameof(TagsText));
    }

    private static string FormatMonth(DateTime date) =>
        date.ToString("yyyy-MM", CultureInfo.InvariantCulture);

    private static string ToImageType(string extension)
    {
        var ext = extension.TrimStart('.').ToUpperInvariant();
        return ext switch
        {
            "JPEG" => "JPG",
            "TIFF" => "TIF",
            "" => "UNKNOWN",
            _ => ext,
        };
    }
}
