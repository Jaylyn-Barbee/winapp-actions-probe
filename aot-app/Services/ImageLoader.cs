using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using System.Runtime.InteropServices;
using Windows.Storage.Streams;
using WinBuffer = Windows.Storage.Streams.Buffer;

namespace PhotoLibrary.Services;

public readonly record struct ImageInfo(int Width, int Height, DateTime? DateTaken);

/// <summary>Image decoding, encoding and pixel I/O using WinRT codecs (AOT-safe, no reflection).</summary>
public static class ImageLoader
{
    private const string DateTakenProperty = "System.Photo.DateTaken";

    public static async Task<ImageInfo> ReadInfoAsync(string path)
    {
        using var stream = File.OpenRead(path);
        using var ras = stream.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(ras);

        DateTime? taken = null;
        try
        {
            var props = await decoder.BitmapProperties.GetPropertiesAsync(new[] { DateTakenProperty });
            if (props.TryGetValue(DateTakenProperty, out var value))
            {
                taken = value.Value switch
                {
                    DateTimeOffset dto => dto.LocalDateTime,
                    string s when DateTime.TryParseExact(s, "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture,
                        DateTimeStyles.None, out var parsed) => parsed,
                    _ => null,
                };
            }
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            taken = null;
        }

        return new ImageInfo((int)decoder.PixelWidth, (int)decoder.PixelHeight, taken);
    }

    /// <summary>Decodes a downscaled thumbnail. Must be called on the UI thread.</summary>
    public static async Task<BitmapImage?> LoadThumbnailAsync(string path, int decodeWidth)
    {
        try
        {
            using var stream = File.OpenRead(path);
            using var ras = stream.AsRandomAccessStream();
            var bitmap = new BitmapImage { DecodePixelWidth = decodeWidth };
            await bitmap.SetSourceAsync(ras);
            return bitmap;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or COMException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>Loads the full-resolution image for display. Must be called on the UI thread.</summary>
    public static async Task<BitmapImage?> LoadFullAsync(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            using var ras = stream.AsRandomAccessStream();
            var bitmap = new BitmapImage();
            await bitmap.SetSourceAsync(ras);
            return bitmap;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or COMException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>Decodes to Bgra8 premultiplied pixels, the format expected by Windows AI imaging APIs.</summary>
    public static async Task<SoftwareBitmap> LoadPremultipliedAsync(string path)
    {
        using var stream = File.OpenRead(path);
        using var ras = stream.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(ras);
        return await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
    }

    public static async Task SavePngAsync(SoftwareBitmap bitmap, string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var stream = File.Create(path);
        using var ras = stream.AsRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, ras);
        encoder.SetSoftwareBitmap(bitmap);
        await encoder.FlushAsync();
    }

    public static byte[] ReadPixels(SoftwareBitmap bitmap)
    {
        int size = bitmap.PixelWidth * bitmap.PixelHeight * 4;
        var buffer = new WinBuffer((uint)size);
        bitmap.CopyToBuffer(buffer);
        buffer.Length = (uint)size;
        var bytes = new byte[size];
        DataReader.FromBuffer(buffer).ReadBytes(bytes);
        return bytes;
    }

    public static SoftwareBitmap CreateBitmap(byte[] bgraPremultiplied, int width, int height)
    {
        var bitmap = new SoftwareBitmap(BitmapPixelFormat.Bgra8, width, height, BitmapAlphaMode.Premultiplied);
        var writer = new DataWriter();
        writer.WriteBytes(bgraPremultiplied);
        bitmap.CopyFromBuffer(writer.DetachBuffer());
        return bitmap;
    }

    /// <summary>Stable, filesystem-safe name for derived outputs of a source photo.</summary>
    public static string DerivedFileName(string sourcePath, string operation)
    {
        var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(sourcePath)))[..16];
        return $"{hash}-{operation}-{DateTime.UtcNow.Ticks}.png";
    }
}
