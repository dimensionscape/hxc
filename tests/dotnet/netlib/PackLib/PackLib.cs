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
}
