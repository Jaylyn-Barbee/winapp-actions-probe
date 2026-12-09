using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Data;
using PhotoLibrary.Models;
using PhotoLibrary.Serialization;
using PhotoLibrary.Services;
using PhotoLibrary.ViewModels;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace PhotoLibrary;

public sealed partial class MainWindow : Window
{
    private readonly LibraryViewModel _vm = new();
    private readonly CollectionViewSource _groupSource = new() { IsSourceGrouped = true };
    private PhotoItem? _current;
    private int _thumbGeneration;
    private bool _suppressTreeEvents;
    private bool _suppressFilterEvents;

    public MainWindow()
    {
        InitializeComponent();
        Title = "Photo Library";
        Closed += (_, _) => SaveLibrary();

        foreach (var name in CropCalculator.PresetNames)
        {
            CropPresetBox.Items.Add(name);
        }

        CropPresetBox.SelectedIndex = 0;

        _suppressFilterEvents = true;
        foreach (var (label, tag) in new[] { ("None", "None"), ("Folder", "Folder"), ("Capture month", "CaptureMonth"), ("Image type", "ImageType") })
        {
            GroupBox.Items.Add(new ComboBoxItem { Content = label, Tag = tag });
        }

        GroupBox.SelectedIndex = 1;
        _suppressFilterEvents = false;
        _vm.Grouping = GroupMode.Folder;
        Thumbs.ItemsSource = _groupSource.View;

        _vm.LoadRecords(LibraryStore.Load());
        _ = LoadRootsAsync();
        RefreshAiStatus();
    }

    private async Task LoadRootsAsync()
    {
        var roots = _vm.Roots.ToList();
        var newPhotos = new List<PhotoItem>();
        foreach (var root in roots)
        {
            var scan = await Task.Run(() => PhotoScanner.Scan(root));
            newPhotos.AddRange(_vm.AddScan(root, scan));
        }

        RefreshAll();
        await ReadCaptureDatesAsync(newPhotos);
    }

    private async void AddFolder_Click(object sender, Microsoft.UI.Xaml.RoutedEventArgs e)
    {
        var picker = new FolderPicker
        {
            SuggestedStartLocation = PickerLocationId.PicturesLibrary,
            ViewMode = PickerViewMode.Thumbnail,
        };
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));

        var folder = await picker.PickSingleFolderAsync();
        if (folder is null)
        {
            return;
        }

        FolderStatus.Text = $"Scanning {folder.Path}...";
        var scan = await Task.Run(() => PhotoScanner.Scan(folder.Path));
        var added = _vm.AddScan(folder.Path, scan);
        RefreshAll();
        FolderStatus.Text = $"Added {added.Count} photos from {folder.Path}.";
        await ReadCaptureDatesAsync(added);
        SaveLibrary();
    }

    private async Task ReadCaptureDatesAsync(List<PhotoItem> items)
    {
        bool changed = false;
        foreach (var item in items)
        {
            try
            {
                var info = await ImageLoader.ReadInfoAsync(item.Path);
                if (info.DateTaken is { } taken)
                {
                    item.SetCaptureDate(taken, fromMetadata: true);
                    changed = true;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
            {
                // Keep the file-date fallback for unreadable or unsupported files.
            }
        }

        if (changed)
        {
            RefreshGroups();
        }
    }

    /// <summary>Rebuilds the folder tree, filter lists and thumbnail groups.</summary>
    private void RefreshAll()
    {
        RebuildFolderTree();
        RebuildFilterBoxes();
        RefreshGroups();
    }

    private void RebuildFolderTree()
    {
        _suppressTreeEvents = true;
        FolderTree.RootNodes.Clear();

        var all = new TreeViewNode { Content = "All photos" };
        FolderTree.RootNodes.Add(all);
        if (_vm.FolderFilter is null)
        {
            FolderTree.SelectedNode = all;
        }

        foreach (var node in _vm.BuildFolderTree())
        {
            var treeNode = CreateTreeNode(node);
            FolderTree.RootNodes.Add(treeNode);
            if (string.Equals(_vm.FolderFilter, node.Path, StringComparison.OrdinalIgnoreCase))
            {
                FolderTree.SelectedNode = treeNode;
            }
        }

        _suppressTreeEvents = false;
    }

    private static TreeViewNode CreateTreeNode(FolderNode folder)
    {
        var node = new TreeViewNode { Content = folder, IsExpanded = true };
        foreach (var child in folder.Children)
        {
            node.Children.Add(CreateTreeNode(child));
        }

        return node;
    }

    private void RebuildFilterBoxes()
    {
        _suppressFilterEvents = true;
        FillBox(TagFilterBox, _vm.TagFilter, _vm.AllTags());
        FillBox(TypeFilterBox, _vm.TypeFilter, _vm.AllTypes());
        FillBox(MonthFilterBox, _vm.MonthFilter, _vm.AllMonths());
        _suppressFilterEvents = false;
    }

    private static void FillBox(ComboBox box, string? selected, IEnumerable<string> values)
    {
        box.Items.Clear();
        box.Items.Add("(any)");
        box.SelectedIndex = 0;
        foreach (var value in values)
        {
            box.Items.Add(value);
            if (value == selected)
            {
                box.SelectedItem = value;
            }
        }
    }

    private void RefreshGroups()
    {
        var groups = _vm.BuildGroups();
        _groupSource.Source = groups;
        FolderStatus.Text = $"{_vm.VisibleCount} photo(s) shown.";
        _thumbGeneration++;
        _ = LoadThumbnailsAsync(_thumbGeneration);
    }

    private async Task LoadThumbnailsAsync(int generation)
    {
        foreach (var photo in _vm.BuildGroups().SelectMany(g => g).ToList())
        {
            if (generation != _thumbGeneration)
            {
                return;
            }

            if (photo.Thumbnail is null)
            {
                photo.Thumbnail = await ImageLoader.LoadThumbnailAsync(photo.Path, 280);
            }
        }
    }

    private void FolderTree_SelectionChanged(TreeView sender, TreeViewSelectionChangedEventArgs args)
    {
        if (_suppressTreeEvents)
        {
            return;
        }

        _vm.FolderFilter = sender.SelectedNode?.Content is FolderNode folder ? folder.Path : null;
        RefreshGroups();
    }

    private void Filter_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressFilterEvents)
        {
            return;
        }

        _vm.Grouping = GroupModeFromTag(GroupBox.SelectedItem as ComboBoxItem);
        _vm.TagFilter = SelectedFilterValue(TagFilterBox);
        _vm.TypeFilter = SelectedFilterValue(TypeFilterBox);
        _vm.MonthFilter = SelectedFilterValue(MonthFilterBox);
        RefreshGroups();
    }

    private static GroupMode GroupModeFromTag(ComboBoxItem? item) => (item?.Tag as string) switch
    {
        "Folder" => GroupMode.Folder,
        "CaptureMonth" => GroupMode.CaptureMonth,
        "ImageType" => GroupMode.ImageType,
        _ => GroupMode.None,
    };

    private static string? SelectedFilterValue(ComboBox box) =>
        box.SelectedIndex <= 0 ? null : box.SelectedItem as string;

    private void ClearFilters_Click(object sender, RoutedEventArgs e)
    {
        _vm.TagFilter = null;
        _vm.TypeFilter = null;
        _vm.MonthFilter = null;
        _vm.FolderFilter = null;
        RefreshAll();
    }

    private void Thumbs_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        var selected = Thumbs.SelectedItems.OfType<PhotoItem>().ToList();
        SelectionStatus.Text = selected.Count == 0 ? "No photos selected." : $"{selected.Count} photo(s) selected.";

        if (e.AddedItems.LastOrDefault() is PhotoItem item)
        {
            _ = ShowPhotoAsync(item);
        }
        else if (selected.Count == 0)
        {
            _current = null;
            Editor.Clear();
        }
    }

    private async Task ShowPhotoAsync(PhotoItem item)
    {
        _current = item;
        await Editor.LoadAsync(DisplayPath(item), item.Edit.Crop, item.Edit.Strokes);
        EditStatus.Text = item.FileName;
        UpdateAiButtons();
    }

    private static string DisplayPath(PhotoItem item) => item.Edit.DerivedPath ?? item.Path;

    private void AddTags_Click(object sender, RoutedEventArgs e)
    {
        var selected = Thumbs.SelectedItems.OfType<PhotoItem>().ToList();
        if (selected.Count == 0)
        {
            SelectionStatus.Text = "Select one or more photos to tag.";
            return;
        }

        var tags = TagInput.Text.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        LibraryViewModel.AddTags(selected, tags);
        TagInput.Text = string.Empty;
        SaveLibrary();
        RebuildFilterBoxes();
        SelectionStatus.Text = $"Tags updated on {selected.Count} photo(s).";
    }

    private void ApplyCrop_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null || !Editor.HasImage)
        {
            return;
        }

        var preset = CropPresetBox.SelectedItem as string ?? "Original";
        var crop = CropCalculator.Compute(preset, Editor.ImageWidth, Editor.ImageHeight);
        SetCrop(crop, preset == "Original" ? "Crop reset to original." : $"Crop preset {preset} applied.");
    }

    private void SuggestCrop_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null || !Editor.HasImage)
        {
            return;
        }

        SetCrop(CropCalculator.Suggest(Editor.ImageWidth, Editor.ImageHeight),
            "Suggested a 4:3 / 3:4 crop from image orientation. Adjust with a preset if needed.");
    }

    private void ClearCrop_Click(object sender, RoutedEventArgs e) =>
        SetCrop(null, "Crop cleared.");

    private void SetCrop(NormRect? crop, string message)
    {
        if (_current is null)
        {
            return;
        }

        _current.Edit.Crop = crop;
        Editor.SetCrop(crop);
        SaveLibrary();
        EditStatus.Text = message;
    }

    private async void RemoveBackground_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null)
        {
            return;
        }

        var photo = _current;
        SetBusy(true, "Removing background on device...");
        try
        {
            var output = Path.Combine(LibraryStore.DerivedDirectory, ImageLoader.DerivedFileName(photo.Path, "cutout"));
            var result = await WindowsAiService.RemoveBackgroundAsync(DisplayPath(photo), output);
            AiStatus.Text = result.Message;
            if (result.Succeeded)
            {
                photo.Edit.DerivedPath = output;
                SaveLibrary();
                await ReloadCurrentAsync(photo);
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            AiStatus.Text = $"Background removal failed: {ex.Message}";
        }
        finally
        {
            SetBusy(false, null);
        }
    }

    private void BrushToggle_Click(object sender, RoutedEventArgs e)
    {
        Editor.BrushMode = BrushToggle.IsChecked == true;
        EditStatus.Text = Editor.BrushMode
            ? "Brush mode: paint over objects to remove, then press Inpaint."
            : "Pan mode: drag to pan, scroll to zoom.";
    }

    private async void Inpaint_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null)
        {
            return;
        }

        if (Editor.Strokes.Count == 0)
        {
            AiStatus.Text = "Paint over the area to remove first (turn on Paint inpaint mask).";
            return;
        }

        var photo = _current;
        SetBusy(true, "Inpainting on device...");
        try
        {
            var output = Path.Combine(LibraryStore.DerivedDirectory, ImageLoader.DerivedFileName(photo.Path, "inpaint"));
            var result = await WindowsAiService.InpaintAsync(DisplayPath(photo), output, Editor.Strokes);
            AiStatus.Text = result.Message;
            if (result.Succeeded)
            {
                photo.Edit.DerivedPath = output;
                photo.Edit.Strokes = new List<BrushStroke>();
                SaveLibrary();
                await ReloadCurrentAsync(photo);
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            AiStatus.Text = $"Inpainting failed: {ex.Message}";
        }
        finally
        {
            SetBusy(false, null);
        }
    }

    private void ClearMask_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null)
        {
            return;
        }

        _current.Edit.Strokes = new List<BrushStroke>();
        Editor.SetStrokes(_current.Edit.Strokes);
        SaveLibrary();
    }

    private async void ResetEdits_Click(object sender, RoutedEventArgs e)
    {
        if (_current is null)
        {
            return;
        }

        _current.Edit = new PhotoEdit();
        SaveLibrary();
        await ReloadCurrentAsync(_current);
        EditStatus.Text = "All edits reset. Original file was never modified.";
    }

    private void Fit_Click(object sender, RoutedEventArgs e) => Editor.FitToView();

    private async Task ReloadCurrentAsync(PhotoItem photo)
    {
        if (!ReferenceEquals(photo, _current))
        {
            return;
        }

        await Editor.LoadAsync(DisplayPath(photo), photo.Edit.Crop, photo.Edit.Strokes);
    }

    private void SetBusy(bool busy, string? message)
    {
        AddFolderButton.IsEnabled = !busy;
        RemoveBackgroundButton.IsEnabled = !busy && _current is not null;
        InpaintButton.IsEnabled = !busy && _current is not null;
        if (message is not null)
        {
            AiStatus.Text = message;
        }
    }

    private void UpdateAiButtons()
    {
        RemoveBackgroundButton.IsEnabled = _current is not null &&
            WindowsAiService.IsReady(WindowsAiService.BackgroundRemovalState());
        InpaintButton.IsEnabled = _current is not null &&
            WindowsAiService.IsReady(WindowsAiService.InpaintingState());
    }

    private void RefreshAiStatus()
    {
        var background = WindowsAiService.BackgroundRemovalState();
        var inpaint = WindowsAiService.InpaintingState();
        AiStatus.Text =
            $"Background removal: {WindowsAiService.Describe(background)}.\n" +
            $"Inpainting: {WindowsAiService.Describe(inpaint)}.";
        UpdateAiButtons();
    }

    private void SaveLibrary()
    {
        try
        {
            LibraryStore.Save(_vm.ToLibraryData());
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            FolderStatus.Text = $"Could not save library: {ex.Message}";
        }
    }
}
