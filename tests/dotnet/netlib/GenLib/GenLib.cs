namespace genlib
{
    public class Holder<T>
    {
        public static bool TryMake(out T v) { v = default(T); return true; }
    }
}
