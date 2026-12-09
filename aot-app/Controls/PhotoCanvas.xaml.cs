using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using PhotoLibrary.Models;
using PhotoLibrary.Services;
using Windows.Foundation;

namespace PhotoLibrary.Controls;

/// <summary>Zoomable, pannable photo canvas with a crop clip and inpainting brush overlay.</summary>
public sealed partial class PhotoCanvas : UserControl
{
    private const double MinZoomFactor = 0.5;
    private const double MaxScale = 32;

    private double _fitScale = 1;
    private double _scale = 1;
    private double _tx;
    private double _ty;
    private double _imageWidth;
    private double _imageHeight;
    private NormRect? _crop;
    private List<BrushStroke> _strokes = new();
    private int _loadGeneration;
    private bool _panning;
    private Point _lastPoint;
    private bool _painting;
    private Polyline? _activeLine;
    private BrushStroke? _activeStroke;

    public PhotoCanvas()
    {
        InitializeComponent();
    }

    /// <summary>When true, dragging paints inpainting mask strokes instead of panning.</summary>
    public bool BrushMode { get; set; }

    /// <summary>Brush radius as a fraction of image width.</summary>
    public double BrushRadius { get; set; } = 0.015;

    public int ImageWidth => (int)_imageWidth;

    public int ImageHeight => (int)_imageHeight;

    public bool HasImage => _imageWidth > 0;

    public async Task LoadAsync(string path, NormRect? crop, List<BrushStroke> strokes)
    {
        int generation = ++_loadGeneration;
        var bitmap = await ImageLoader.LoadFullAsync(path);
        if (generation != _loadGeneration)
        {
            return;
        }

        if (bitmap is null)
        {
            Clear();
            return;
        }

        _imageWidth = bitmap.PixelWidth;
        _imageHeight = bitmap.PixelHeight;
        Picture.Source = bitmap;
        Layer.Width = _imageWidth;
        Layer.Height = _imageHeight;
        Overlay.Width = _imageWidth;
        Overlay.Height = _imageHeight;
        Layer.Visibility = Visibility.Visible;
        Placeholder.Visibility = Visibility.Collapsed;

        _crop = crop;
        _strokes = strokes;
        Redraw();
        FitToView();
    }

    public void Clear()
    {
        _imageWidth = 0;
        _imageHeight = 0;
        Picture.Source = null;
        Layer.Visibility = Visibility.Collapsed;
        Overlay.Children.Clear();
        Placeholder.Visibility = Visibility.Visible;
    }

    public NormRect? Crop => _crop;

    public IReadOnlyList<BrushStroke> Strokes => _strokes;

    public void SetCrop(NormRect? crop)
    {
        _crop = crop;
        Redraw();
        FitToView();
    }

    public void SetStrokes(List<BrushStroke> strokes)
    {
        _strokes = strokes;
        Redraw();
    }

    public void FitToView()
    {
        if (!HasImage)
        {
            return;
        }

        double vw = Viewport.ActualWidth;
        double vh = Viewport.ActualHeight;
        if (vw <= 0 || vh <= 0)
        {
            return;
        }

        GetVisibleRegion(out double rx, out double ry, out double rw, out double rh);
        _fitScale = Math.Min(vw / rw, vh / rh);
        _scale = _fitScale;
        _tx = (vw - rw * _scale) / 2 - rx * _scale;
        _ty = (vh - rh * _scale) / 2 - ry * _scale;
        ApplyTransform();
    }

    private void GetVisibleRegion(out double x, out double y, out double w, out double h)
    {
        if (_crop is { } c)
        {
            x = c.X * _imageWidth;
            y = c.Y * _imageHeight;
            w = c.Width * _imageWidth;
            h = c.Height * _imageHeight;
        }
        else
        {
            x = 0;
            y = 0;
            w = _imageWidth;
            h = _imageHeight;
        }
    }

    private void ApplyTransform()
    {
        ZoomScale.ScaleX = _scale;
        ZoomScale.ScaleY = _scale;
        Translate.X = _tx;
        Translate.Y = _ty;
    }

    private void Redraw()
    {
        if (!HasImage)
        {
            return;
        }

        Layer.Clip = _crop is { } c
            ? new RectangleGeometry { Rect = new Rect(c.X * _imageWidth, c.Y * _imageHeight, c.Width * _imageWidth, c.Height * _imageHeight) }
            : null;

        Overlay.Children.Clear();
        foreach (var stroke in _strokes)
        {
            Overlay.Children.Add(CreateLine(stroke));
        }
    }

    private Polyline CreateLine(BrushStroke stroke)
    {
        var line = new Polyline
        {
            Stroke = new SolidColorBrush(Color.FromArgb(110, 255, 64, 64)),
            StrokeThickness = Math.Max(1, stroke.Radius * 2 * _imageWidth),
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
        };
        foreach (var point in stroke.Points)
        {
            line.Points.Add(new Point(point.X * _imageWidth, point.Y * _imageHeight));
        }

        if (stroke.Points.Count == 1)
        {
            line.Points.Add(line.Points[0]);
        }

        return line;
    }

    private void Viewport_SizeChanged(object sender, SizeChangedEventArgs e) => FitToView();

    private void Viewport_PointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        if (!HasImage)
        {
            return;
        }

        var point = e.GetCurrentPoint(Viewport);
        int delta = point.Properties.MouseWheelDelta;
        if (delta == 0)
        {
            return;
        }

        double factor = Math.Pow(1.0015, delta);
        double newScale = Math.Clamp(_scale * factor, _fitScale * MinZoomFactor, MaxScale);
        factor = newScale / _scale;

        // Keep the image point under the pointer fixed while zooming.
        _tx = point.Position.X - (point.Position.X - _tx) * factor;
        _ty = point.Position.Y - (point.Position.Y - _ty) * factor;
        _scale = newScale;
        ApplyTransform();
        e.Handled = true;
    }

    private void Viewport_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (!HasImage || !e.GetCurrentPoint(Viewport).Properties.IsLeftButtonPressed)
        {
            return;
        }

        Viewport.CapturePointer(e.Pointer);
        if (BrushMode)
        {
            _painting = true;
            _activeStroke = new BrushStroke { Radius = BrushRadius };
            _activeStroke.Points.Add(ToNormalized(e));
            _strokes.Add(_activeStroke);
            _activeLine = CreateLine(_activeStroke);
            Overlay.Children.Add(_activeLine);
        }
        else
        {
            _panning = true;
            _lastPoint = e.GetCurrentPoint(Viewport).Position;
        }

        e.Handled = true;
    }

    private void Viewport_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (_painting && _activeStroke is not null && _activeLine is not null)
        {
            _activeStroke.Points.Add(ToNormalized(e));
            _activeLine.Points.Add(new Point(
                _activeStroke.Points[^1].X * _imageWidth,
                _activeStroke.Points[^1].Y * _imageHeight));
        }
        else if (_panning)
        {
            var position = e.GetCurrentPoint(Viewport).Position;
            _tx += position.X - _lastPoint.X;
            _ty += position.Y - _lastPoint.Y;
            _lastPoint = position;
            ApplyTransform();
        }
    }

    private void Viewport_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _panning = false;
        _painting = false;
        _activeStroke = null;
        _activeLine = null;
        Viewport.ReleasePointerCaptures();
    }

    private NormPoint ToNormalized(PointerRoutedEventArgs e)
    {
        var position = e.GetCurrentPoint(Layer).Position;
        return new NormPoint
        {
            X = Math.Clamp(position.X / _imageWidth, 0, 1),
            Y = Math.Clamp(position.Y / _imageHeight, 0, 1),
        };
    }
}
