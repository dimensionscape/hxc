// A class of the host program that scripts extend
class HostBase
{
	public var name:String;
	public var count:Int;

	public function new(name:String)
	{
		this.name = name;
		count = 3;
		started();
	}

	public function started():Void {}

	public function hello():String
	{
		return "host " + name + " " + extra();
	}

	public function extra():String
	{
		return "plain";
	}

	public function add(by:Int):Int
	{
		return count = count + by;
	}

	// These take any number of arguments, which C++ passes on as one list and js one by one
	public function total(tag:String, ...of:Int):String
	{
		var sum = 0;
		for (i in of) sum += i;
		return tag + of.length + ":" + sum;
	}

	public function gather(...all:Dynamic):String
	{
		return all.length + Std.string(all.toArray());
	}

	// The host's own calls, of which some give a single list
	public function totals():String
	{
		return [total("p", 1, 2), total("q"), gather([1, 2]), gather("a", [1]), gather(), "" + HostUtil.sum(3, 4), HostUtil.listed([5, 6])].join(" ");
	}

	public function same(other:HostBase):Bool
	{
		return other == this;
	}
}
