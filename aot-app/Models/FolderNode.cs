namespace PhotoLibrary.Models;

/// <summary>A folder in the browser tree, with the number of photos at or below it.</summary>
public sealed class FolderNode
{
    public FolderNode(string path, string name)
    {
        Path = path;
        Name = name;
    }

    public string Path { get; }

    public string Name { get; }

    public int Count { get; set; }

    public List<FolderNode> Children { get; } = new();

    public override string ToString() => $"{Name} ({Count})";
}
