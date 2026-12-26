enum HostShape
{
	Dot;
	Box(w:Int, h:Int);
	Pair(a:HostShape, b:HostShape);
}
