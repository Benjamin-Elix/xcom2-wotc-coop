// Used by two-copies.ps1. The game will only start when it can create its single-instance mutex
// (UnrealEngine3_8) itself: a second copy finds the first copy's and exits with code 1 within 0.2 s,
// and a copy that cannot create it at all (the name taken by another kind of object) exits the same way
// (both found 06.12.2026). This closes that mutex inside the first copy once it is running, so the second
// copy can create its own. Nothing else in the game is touched, and nothing is left behind when the
// copies are closed.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class CoopInstanceLock
{
    [StructLayout(LayoutKind.Sequential)]
    struct HandleEntry
    {
        public IntPtr Object;
        public IntPtr UniqueProcessId;
        public IntPtr HandleValue;
        public uint GrantedAccess;
        public ushort CreatorBackTraceIndex;
        public ushort ObjectTypeIndex;
        public uint HandleAttributes;
        public uint Reserved;
    }

    const int SystemExtendedHandleInformation = 64;
    const int ObjectNameInformation = 1;
    const int ObjectTypeInformation = 2;
    const int StatusInfoLengthMismatch = unchecked((int)0xC0000004);
    const uint ProcessDupHandle = 0x40;
    const uint DuplicateCloseSource = 1;
    const uint DuplicateSameAccess = 2;

    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int retLen);
    [DllImport("ntdll.dll")] static extern int NtQueryObject(IntPtr h, int cls, IntPtr buf, int len, out int retLen);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DuplicateHandle(IntPtr srcProc, IntPtr srcHandle, IntPtr dstProc, out IntPtr dstHandle, uint access, bool inherit, uint options);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

    // The UNICODE_STRING at the start of what NtQueryObject returns for a name or a type.
    static string QueryString(IntPtr h, int cls)
    {
        int len = 0x2000;
        IntPtr buf = Marshal.AllocHGlobal(len);
        try
        {
            int ret;
            if (NtQueryObject(h, cls, buf, len, out ret) != 0) return null;
            ushort bytes = (ushort)Marshal.ReadInt16(buf);
            IntPtr text = Marshal.ReadIntPtr(buf, IntPtr.Size == 8 ? 8 : 4);
            return (text == IntPtr.Zero || bytes == 0) ? "" : Marshal.PtrToStringUni(text, bytes / 2);
        }
        finally { Marshal.FreeHGlobal(buf); }
    }

    // Closes, inside process Pid, every handle to a mutex whose name ends with NameEnd. Returns what it did.
    public static List<string> Release(int pid, string nameEnd)
    {
        List<string> log = new List<string>();
        int size = 1 << 22, ret, status;
        IntPtr buf;
        while (true)
        {
            buf = Marshal.AllocHGlobal(size);
            status = NtQuerySystemInformation(SystemExtendedHandleInformation, buf, size, out ret);
            if (status != StatusInfoLengthMismatch) break;
            Marshal.FreeHGlobal(buf);
            size = Math.Max(size * 2, ret + 0x10000);
        }
        if (status != 0)
        {
            Marshal.FreeHGlobal(buf);
            log.Add("could not list handles: 0x" + status.ToString("X"));
            return log;
        }
        IntPtr proc = OpenProcess(ProcessDupHandle, false, pid);
        if (proc == IntPtr.Zero)
        {
            Marshal.FreeHGlobal(buf);
            log.Add("could not open the game process: " + Marshal.GetLastWin32Error());
            return log;
        }
        long count = Marshal.ReadIntPtr(buf).ToInt64();
        int entrySize = Marshal.SizeOf(typeof(HandleEntry));
        long first = buf.ToInt64() + IntPtr.Size * 2;
        for (long i = 0; i < count; i++)
        {
            HandleEntry e = (HandleEntry)Marshal.PtrToStructure(new IntPtr(first + i * entrySize), typeof(HandleEntry));
            if (e.UniqueProcessId.ToInt64() != pid) continue;
            IntPtr copy;
            if (!DuplicateHandle(proc, e.HandleValue, GetCurrentProcess(), out copy, 0, false, DuplicateSameAccess)) continue;
            // The type first: asking for the name of some kinds of handle (pipes) can hang.
            string type = QueryString(copy, ObjectTypeInformation);
            string name = type == "Mutant" ? QueryString(copy, ObjectNameInformation) : null;
            CloseHandle(copy);
            if (name == null || !name.EndsWith(nameEnd)) continue;
            IntPtr none;
            bool closed = DuplicateHandle(proc, e.HandleValue, IntPtr.Zero, out none, 0, false, DuplicateCloseSource);
            log.Add((closed ? "released " : "could not release ") + name + " (handle 0x" + e.HandleValue.ToInt64().ToString("X") + ")");
        }
        CloseHandle(proc);
        Marshal.FreeHGlobal(buf);
        if (log.Count == 0) log.Add("no mutex ending with " + nameEnd + " in process " + pid);
        return log;
    }
}
