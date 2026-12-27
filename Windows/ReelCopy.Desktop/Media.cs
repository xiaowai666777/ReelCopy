using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using ReelCopy.Core;

namespace ReelCopy.Desktop;

internal sealed class Tile(Asset asset) : INotifyPropertyChanged
{
    public Asset Asset => asset;
    public string Name => asset.Name;
    public string Format => asset.Format;
    public string Size => Library.Bytes(asset.Size);
    public string Time => $"{asset.Shot:yyyy-MM-dd HH:mm:ss}  ·  {(asset.Paired ? "同名素材时间" : asset.FromMetadata ? "拍摄时间" : "修改时间")}";
    public string Detail => $"{asset.Shot:HH:mm:ss}  ·  {Size}";
    public string Tip => $"{asset.Path}\n{Time}   ·   {Size}\n右键在默认应用中预览";
    public string Glyph => asset.Kind switch { Kind.Raw => "\uE722", Kind.Video => "\uE714",
        Kind.Sidecar => "\uE8A5", _ => "\uEB9F" };
    private bool selected = true;
    public bool Selected
    {
        get => selected;
        set { if (selected == value) return; selected = value; Changed(nameof(Selected)); }
    }
    private WeakReference<ImageSource>? thumbnail;
    private bool loading, unavailable;
    public ImageSource? Thumbnail => thumbnail?.TryGetTarget(out var image) == true ? image : null;
    public event PropertyChangedEventHandler? PropertyChanged;
    private void Changed(string name) => PropertyChanged?.Invoke(this,new(name));
    private static readonly SemaphoreSlim Throttle = new(3);
    private static readonly Queue<ImageSource> Recent = new();
    public async Task LoadAsync(Func<bool> visible)
    {
        if (unavailable || loading || Thumbnail != null || asset.Kind == Kind.Sidecar) return;
        loading = true;
        await Throttle.WaitAsync();
        try
        {
            if (!visible()) return;
            var image = await Task.Run(() => WindowsMedia.Preview(asset.Path));
            if (image == null) { unavailable = true; return; }
            thumbnail = new(image);
            Recent.Enqueue(image);
            if (Recent.Count > 120) Recent.Dequeue();
            Changed(nameof(Thumbnail));
        }
        finally { Throttle.Release(); loading = false; }
    }
}

internal static class WindowsMedia
{
    // Windows property handlers read EXIF and media date fields without materializing the video.
    [StructLayout(LayoutKind.Sequential, Pack=4)]
    private struct PropertyKey(Guid guid, uint id)
    {
        public Guid Category = guid;
        public uint Id = id;
    }
    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct Variant
    {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public long FileTime;
    }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        void GetCount(out uint count);
        void GetAt(uint index,out PropertyKey key);
        void GetValue(ref PropertyKey key,out Variant variant);
    }
    [DllImport("shell32.dll",CharSet=CharSet.Unicode,PreserveSig=false)]
    private static extern void SHGetPropertyStoreFromParsingName(string path,IntPtr ctx,uint flags,
        ref Guid iid,[MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref Variant value);
    [StructLayout(LayoutKind.Sequential)]
    private struct ThumbSize(int size) { public int W = size, H = size; }
    [ComImport,Guid("BCC18B79-BA16-442F-80C4-8A59C30C463B"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IImageFactory { void GetImage(ThumbSize size, int flags, out IntPtr bitmap); }
    [DllImport("shell32.dll",CharSet=CharSet.Unicode,PreserveSig=false)]
    private static extern void SHCreateItemFromParsingName(string path,IntPtr ctx,ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out IImageFactory factory);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr handle);
    public static DateTime? DateTaken(string path, Kind kind)
    {
        if (kind == Kind.Sidecar) return null;
        var iid = typeof(IPropertyStore).GUID;
        var key = kind == Kind.Video
            ? new PropertyKey(new("2E4B640D-5019-46D8-8881-55414CC5CAA0"),100)
            : new PropertyKey(new("14B81DA1-0135-4D31-96D9-6CBFC9671A99"),36867);
        IPropertyStore? store = null;
        Variant value = default;
        try
        {
            SHGetPropertyStoreFromParsingName(path,IntPtr.Zero,0,ref iid,out store);
            store.GetValue(ref key,out value);
            if (value.Type == 64 && value.FileTime > 0)
            {
                var result = DateTime.FromFileTime(value.FileTime);
                if (result.Year > 1900) return result;
            }
        }
        catch (Exception e) when (e is COMException or ArgumentException or IOException or UnauthorizedAccessException or NotSupportedException) { }
        finally { PropVariantClear(ref value); if (store != null) Marshal.ReleaseComObject(store); }
        return null;
    }
    public static BitmapSource? Preview(string path)
    {
        var iid = typeof(IImageFactory).GUID;
        IImageFactory? factory = null;
        IntPtr bitmap = IntPtr.Zero;
        try
        {
            SHCreateItemFromParsingName(path,IntPtr.Zero,ref iid,out factory);
            factory.GetImage(new(320),8,out bitmap); // SIIGBF_THUMBNAILONLY
            if (bitmap == IntPtr.Zero) return null;
            var image = Imaging.CreateBitmapSourceFromHBitmap(bitmap,IntPtr.Zero,Int32Rect.Empty,BitmapSizeOptions.FromEmptyOptions());
            image.Freeze();
            return image;
        }
        catch (Exception e) when (e is COMException or ArgumentException or IOException or InvalidOperationException or UnauthorizedAccessException or NotSupportedException) { return null; }
        finally
        {
            if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
            if (factory != null) Marshal.ReleaseComObject(factory);
        }
    }
}
