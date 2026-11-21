namespace genlib
{
    public class Holder<T>
    {
        public static bool TryMake(out T v) { v = default(T); return true; }
    }

    public class Pair<A, B>
    {
        public A First;
        public B Second;
        public string Show() { return First + "/" + Second; }
        public A GetFirst() { return First; }
    }

    public class Same<T> : Pair<T, T> {}

    public class Swap<A, B> : Pair<B, A> {}
}
