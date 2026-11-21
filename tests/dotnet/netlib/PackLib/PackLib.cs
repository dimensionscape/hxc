// PackLib: members a --dotnet build on the .NET reference pack leaves out, because Haxe cannot express them,
// beside ordinary ones that still work. Built for net10.0, so it references System.Runtime as the pack does.
namespace packlib
{
    // Static abstract interface members, a method, a property and an event, as generic math declares the first
    // two: called only through a constrained type parameter.
    public interface IShape
    {
        static abstract IShape Make();
        static abstract int Corners { get; }
        static abstract event System.Action Changed;
        int Sides();
    }

    public class Square : IShape
    {
        public static IShape Make() { return new Square(); }
        public static int Corners { get { return 4; } }
        public static event System.Action Changed { add { } remove { } }
        public int Sides() { return 4; }
    }

    // A ref return beside a plain one.
    public class Store
    {
        int v = 3;
        public ref int Slot() { return ref v; }
        public int Plain() { return v; }
    }

    // A ref-returning indexer (as Span's is) beside a plain method.
    public class RefIdx
    {
        int[] a = { 1, 2, 3 };
        public ref int this[int i] { get { return ref a[i]; } }
        public int Get(int i) { return a[i]; }
    }

    // Span-taking and Span-returning members, beside an array overload that still converts.
    public static class Spans
    {
        public static int Sum(System.ReadOnlySpan<int> s) { int t = 0; foreach (var x in s) t += x; return t; }
        public static int Sum(int[] a) { return Sum(new System.ReadOnlySpan<int>(a)); }
        public static System.Span<int> Make() { return new System.Span<int>(new int[2]); }
    }

    // A function pointer return beside a plain method.
    public unsafe static class Fp
    {
        public static delegate*<int, int> Get() { return null; }
        public static int One() { return 1; }
    }

    // Delegates over a ref struct, over such a delegate, and over a function pointer: none can be a Haxe function,
    // so none is converted, and the members that take one are left out beside a surviving one.
    public delegate int SpanFn(System.ReadOnlySpan<int> s);
    public delegate int SpanFnUser(SpanFn f);
    public unsafe delegate int FpFn(delegate*<int, int> p);

    public static class Delegates
    {
        public static int UseSpan(SpanFn f) { return 0; }
        public static int UseUser(SpanFnUser f) { return 0; }
        public static unsafe int UseFp(FpFn f) { return 0; }
        public static int Ok() { return 7; }
    }

    // Two delegates that name each other, one of which reaches a ref struct: both are unconverted whichever
    // is looked up first. Each class has one user, so each case reaches one delegate first.
    public delegate int CycA(CycB b, System.ReadOnlySpan<int> s);
    public delegate int CycB(CycA a);

    public static class CycUsesB
    {
        public static int UseB(CycB b) { return 0; }
        public static int Ok() { return 8; }
    }

    public static class CycUsesA
    {
        public static int UseA(CycA a) { return 0; }
        public static int Ok() { return 9; }
    }

    // Both delegates asked about in one build, in each order: a wrong answer cached for the second while the
    // first was computed would let its user survive.
    public static class CycAThenB
    {
        public static int UseA(CycA a) { return 0; }
        public static int UseB(CycB b) { return 0; }
        public static int Ok() { return 10; }
    }

    public static class CycBThenA
    {
        public static int UseB(CycB b) { return 0; }
        public static int UseA(CycA a) { return 0; }
        public static int Ok() { return 11; }
    }

    // A class whose abstract member takes a ref struct: a Haxe subclass cannot override it.
    public abstract class Reader
    {
        public abstract int Read(System.ReadOnlySpan<byte> b);
        public abstract int Count();
        public int Twice() { return Count() * 2; }
    }

    // An abstract indexer over a ref struct: it has no property of its own in Haxe, so its accessor is the entry.
    public abstract class Lookup
    {
        public abstract int this[System.ReadOnlySpan<char> k] { get; }
    }

    // Parameters C# lets a caller leave out: a default value of each kind, a params array and [Optional]. --dotnet
    // makes them optional on static and non-virtual members only; V keeps every parameter required.
    public class Opt
    {
        public Opt() { }
        public static string Str(string s = "dflt") { return s ?? "null"; }
        public static int Num(int a, int b = 7) { return a + b; }
        public static string Mid(int a, string s = "m", int c = 3) { return a + s + c; }
        public static string NulDef(double? x = 1.5) { return x.Value.ToString(System.Globalization.CultureInfo.InvariantCulture); }
        public static string Dec(decimal d = 1.25m) { return d.ToString(System.Globalization.CultureInfo.InvariantCulture); }
        public static int Params(int a, params int[] rest) { return rest.Length; }
        public static string Optl([System.Runtime.InteropServices.Optional] object o) { return o == null ? "null" : o.GetType().Name; }
        public static string Pick(int a) { return "one"; }
        public static string Pick(int a, int b = 0) { return "two"; }
        public virtual int V(int a, int b = 1) { return a + b; }
        // A caller-info parameter: C# passes the caller's name, so --dotnet keeps it required; n stays optional.
        public static string Caller(int n = 7, [System.Runtime.CompilerServices.CallerMemberName] string name = null) { return n + ":" + (name ?? "null"); }
    }

    // A constructor with an optional parameter, and a struct's: `new OptStruct()` in C# is the zeroed value, not
    // the constructor with its parameter left out.
    public class OptCtor
    {
        public int N;
        public OptCtor(int n = 5) { N = n; }
    }

    public struct OptStruct
    {
        public int N;
        public OptStruct(int n = 5) { N = n; }
    }
}
