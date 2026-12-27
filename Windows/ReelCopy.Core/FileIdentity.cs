using Microsoft.Win32.SafeHandles;
using System.Runtime.InteropServices;

namespace ReelCopy.Core;

internal static class FileIdentity
{
    // BY_HANDLE_FILE_INFORMATION contains 13 DWORDs. This check prevents resuming into a hard link.
    [StructLayout(LayoutKind.Sequential)]
    private struct HandleInfo
    {
        public uint Attributes, CreationLo, CreationHi, AccessLo, AccessHi, WriteLo, WriteHi;
        public uint Volume, SizeHi, SizeLo, Links, IndexHi, IndexLo;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out HandleInfo info);

    [DllImport("kernel32.dll",EntryPoint="GetVolumeInformationW",ExactSpelling=true,CharSet=CharSet.Unicode)]
    private static extern bool GetVolumeInformation(string root, IntPtr name, uint length, out uint serial,
        out uint maxName, out uint flags, IntPtr fileSystem, uint size);

    internal static uint? Serial(string path)
    {
        if (OperatingSystem.IsWindows() && Path.GetPathRoot(path) is { Length:3 } root &&
            GetVolumeInformation(root,IntPtr.Zero,0,out uint serial,out _,out _,IntPtr.Zero,0))
            return serial;
        return null;
    }

    internal static bool HasOneLink(string path)
    {
        if (!OperatingSystem.IsWindows()) return false;
        using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return GetFileInformationByHandle(handle, out var info) && info.Links == 1;
    }
}
