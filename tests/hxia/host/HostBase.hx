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

	public function same(other:HostBase):Bool
	{
		return other == this;
	}
}
