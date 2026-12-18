// OvlLib: a class whose constructors mirror those of .NET 10's System.IO.FileStream, with the library's own types in
// place of the framework's: Mode, Acc, Share and Opt for FileMode, FileAccess, FileShare and FileOptions, Handle for
// SafeFileHandle and Opts for FileStreamOptions. Each constructor sets Which to its own parameter list. Span.FromMs mirrors
// .NET 10's TimeSpan.FromMilliseconds overloads, each returning its own parameter list.
using System;
namespace ovllib {
	public enum Mode { Open, Create }
	public enum Acc { Read, Write, ReadWrite }
	public enum Share { None, Read, ReadWrite }
	public enum Opt { None, Asynchronous }
	public class Handle { }
	public class Opts { }
	public class Fs {
		public string Which;
		public Fs(Handle h, Acc a) { Which = "Handle, Acc"; }
		public Fs(Handle h, Acc a, int size) { Which = "Handle, Acc, int"; }
		public Fs(Handle h, Acc a, int size, bool async) { Which = "Handle, Acc, int, bool"; }
		public Fs(IntPtr p, Acc a) { Which = "IntPtr, Acc"; }
		public Fs(IntPtr p, Acc a, bool owns) { Which = "IntPtr, Acc, bool"; }
		public Fs(IntPtr p, Acc a, bool owns, int size) { Which = "IntPtr, Acc, bool, int"; }
		public Fs(IntPtr p, Acc a, bool owns, int size, bool async) { Which = "IntPtr, Acc, bool, int, bool"; }
		public Fs(string path, Opts o) { Which = "string, Opts"; }
		public Fs(string path, Mode m) { Which = "string, Mode"; }
		public Fs(string path, Mode m, Acc a) { Which = "string, Mode, Acc"; }
		public Fs(string path, Mode m, Acc a, Share s) { Which = "string, Mode, Acc, Share"; }
		public Fs(string path, Mode m, Acc a, Share s, int size) { Which = "string, Mode, Acc, Share, int"; }
		public Fs(string path, Mode m, Acc a, Share s, int size, bool async) { Which = "string, Mode, Acc, Share, int, bool"; }
		public Fs(string path, Mode m, Acc a, Share s, int size, Opt o) { Which = "string, Mode, Acc, Share, int, Opt"; }
	}	public static class Span {
		public static string FromMs(double value) { return "double"; }
		public static string FromMs(long milliseconds) { return "long"; }
		public static string FromMs(long milliseconds, long microseconds = 0) { return "long, long"; }
	}
}
