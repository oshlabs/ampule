defmodule AmpuleTest do
  use ExUnit.Case
  doctest Ampule

  test "greets the world" do
    assert Ampule.hello() == :world
  end
end
