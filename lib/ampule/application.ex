defmodule Ampule.Application do
  @moduledoc false
  # What Ampule keeps running: the storage of the programs that runners share.
  # The functions of Ampule need none of it. It is here for Ampule.Runner.

  use Application

  @impl true
  def start(_type, _args) do
    Supervisor.start_link([Ampule.Runner.Programs], strategy: :one_for_one, name: __MODULE__)
  end
end
