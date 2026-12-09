using PhotoLibrary.Models;
using PhotoLibrary.Serialization;
using PhotoLibrary.Services;

namespace PhotoLibrary.ViewModels;

/// <summary>Owns the photo catalogue (references only), filtering, grouping, folder tree and tags.</summary>
public sealed class LibraryViewModel : ObservableObject
{
    private readonly List<string> _roots = new();
    private readonly HashSet<string> _directories = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, PhotoItem> _photos = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, PhotoRecord> _records = new(StringComparer.OrdinalIgnoreCase);

    private string? _folderFilter;
    private string? _tagFilter;
    private string? _typeFilter;
    private string? _monthFilter;
    private GroupMode _grouping = GroupMode.Folder;

    public IReadOnlyList<string> Roots => _roots;

    public IEnumerable<PhotoItem> Photos => _photos.Values;

    public string? FolderFilter
    {
        get => _folderFilter;
        set => SetProperty(ref _folderFilter, value);
    }

    public string? TagFilter
    {
        get => _tagFilter;
        set => SetProperty(ref _tagFilter, value);
    }

    public string? TypeFilter
    {
        get => _typeFilter;
        set => SetProperty(ref _typeFilter, value);
    }

    public string? MonthFilter
    {
        get => _monthFilter;
        set => SetProperty(ref _monthFilter, value);
    }

    public GroupMode Grouping
    {
        get => _grouping;
        set => SetProperty(ref _grouping, value);
    }

    public int VisibleCount { get; private set; }

    public void LoadRecords(LibraryData data)
    {
        _roots.Clear();
        foreach (var folder in data.Folders)
        {
            if (!_roots.Contains(folder.Path, StringComparer.OrdinalIgnoreCase))
            {
                _roots.Add(folder.Path);
            }
        }

        _records.Clear();
        foreach (var record in data.Photos)
        {
            _records[record.Path] = record;
        }
    }

    /// <summary>Adds scan results for a root. Must run on the UI thread.</summary>
    public List<PhotoItem> AddScan(string root, ScanResult scan)
    {
        if (!_roots.Contains(root, StringComparer.OrdinalIgnoreCase))
        {
            _roots.Add(root);
        }

        _directories.Add(root);
        foreach (var dir in scan.Directories)
        {
            _directories.Add(dir);
        }

        var added = new List<PhotoItem>();
        foreach (var file in scan.Images)
        {
            if (_photos.ContainsKey(file))
            {
                continue;
            }

            DateTime fallback;
            try
            {
                fallback = File.GetLastWriteTime(file);
            }
            catch (IOException)
            {
                continue;
            }

            var item = new PhotoItem(file, fallback);
            if (_records.TryGetValue(file, out var record))
            {
                item.SetTags(record.Tags);
                item.Edit = record.Edit;
            }

            _photos[file] = item;
            added.Add(item);
        }

        return added;
    }

    public void RemoveRoot(string root)
    {
        _roots.RemoveAll(r => string.Equals(r, root, StringComparison.OrdinalIgnoreCase));
        _directories.RemoveWhere(d => IsUnder(d, root));
        foreach (var path in _photos.Keys.Where(p => IsUnder(p, root)).ToList())
        {
            _photos.Remove(path);
        }

        if (FolderFilter is not null && IsUnder(FolderFilter, root))
        {
            FolderFilter = null;
        }
    }

    public IEnumerable<string> AllTags() =>
        _photos.Values.SelectMany(p => p.Tags).Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(t => t, StringComparer.OrdinalIgnoreCase);

    public IEnumerable<string> AllTypes() =>
        _photos.Values.Select(p => p.ImageType).Distinct().OrderBy(t => t, StringComparer.Ordinal);

    public IEnumerable<string> AllMonths() =>
        _photos.Values.Select(p => p.CaptureMonth).Distinct().OrderByDescending(m => m, StringComparer.Ordinal);

    /// <summary>Builds the folder hierarchy for every root, with counts including subfolders.</summary>
    public List<FolderNode> BuildFolderTree()
    {
        var nodes = new Dictionary<string, FolderNode>(StringComparer.OrdinalIgnoreCase);
        var roots = new List<FolderNode>();
        foreach (var root in _roots)
        {
            var node = new FolderNode(root, Path.GetFileName(root.TrimEnd(Path.DirectorySeparatorChar)) is { Length: > 0 } name ? name : root);
            nodes[root] = node;
            roots.Add(node);
        }

        foreach (var dir in _directories.OrderBy(d => d.Length))
        {
            if (nodes.ContainsKey(dir))
            {
                continue;
            }

            var parent = Path.GetDirectoryName(dir);
            if (parent is not null && nodes.TryGetValue(parent, out var parentNode))
            {
                var node = new FolderNode(dir, Path.GetFileName(dir));
                nodes[dir] = node;
                parentNode.Children.Add(node);
            }
        }

        foreach (var photo in _photos.Values)
        {
            var path = photo.FolderPath;
            while (path is not null && nodes.TryGetValue(path, out var node))
            {
                node.Count++;
                path = Path.GetDirectoryName(path);
            }
        }

        return roots;
    }

    /// <summary>Applies filters and grouping. Returns groups in display order and updates <see cref="VisibleCount"/>.</summary>
    public List<PhotoGroup> BuildGroups()
    {
        IEnumerable<PhotoItem> query = _photos.Values;
        if (FolderFilter is { } folder)
        {
            query = query.Where(p => IsUnder(p.FolderPath, folder));
        }

        if (TagFilter is { } tag)
        {
            query = query.Where(p => p.Tags.Contains(tag, StringComparer.OrdinalIgnoreCase));
        }

        if (TypeFilter is { } type)
        {
            query = query.Where(p => p.ImageType == type);
        }

        if (MonthFilter is { } month)
        {
            query = query.Where(p => p.CaptureMonth == month);
        }

        var visible = query.OrderBy(p => p.CaptureDate).ThenBy(p => p.Path, StringComparer.OrdinalIgnoreCase).ToList();
        VisibleCount = visible.Count;

        var groups = new Dictionary<string, PhotoGroup>(StringComparer.OrdinalIgnoreCase);
        foreach (var photo in visible)
        {
            var key = GroupKey(photo);
            if (!groups.TryGetValue(key, out var group))
            {
                group = new PhotoGroup(key);
                groups[key] = group;
            }

            group.Add(photo);
        }

        return groups.Values.OrderBy(g => g.Key, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static void AddTags(IEnumerable<PhotoItem> items, IEnumerable<string> tags)
    {
        var newTags = tags.Select(t => t.Trim()).Where(t => t.Length > 0).ToList();
        foreach (var item in items)
        {
            var merged = item.Tags.Concat(newTags).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            item.SetTags(merged);
        }
    }

    public LibraryData ToLibraryData()
    {
        var data = new LibraryData();
        foreach (var root in _roots)
        {
            data.Folders.Add(new FolderRecord { Path = root });
        }

        foreach (var photo in _photos.Values)
        {
            if (photo.Tags.Count == 0 && photo.Edit.IsEmpty)
            {
                continue;
            }

            data.Photos.Add(new PhotoRecord
            {
                Path = photo.Path,
                Tags = photo.Tags.ToList(),
                Edit = photo.Edit,
            });
        }

        return data;
    }

    public PhotoItem? Find(string path) => _photos.GetValueOrDefault(path);

    private string GroupKey(PhotoItem photo) => Grouping switch
    {
        GroupMode.Folder => photo.FolderPath,
        GroupMode.CaptureMonth => photo.CaptureMonth,
        GroupMode.ImageType => photo.ImageType,
        _ => "All photos",
    };

    private static bool IsUnder(string path, string root)
    {
        if (string.Equals(path, root, StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        var prefix = root.EndsWith(Path.DirectorySeparatorChar) ? root : root + Path.DirectorySeparatorChar;
        return path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    }
}
