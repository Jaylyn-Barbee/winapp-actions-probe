namespace PhotoLibrary.Models;

public enum GroupMode
{
    None,
    Folder,
    CaptureMonth,
    ImageType,
}

/// <summary>A named group of photos, used as the grouped source for the thumbnail grid.</summary>
public sealed class PhotoGroup : List<PhotoItem>
{
    public PhotoGroup(string key)
    {
        Key = key;
    }

    public string Key { get; }
}
