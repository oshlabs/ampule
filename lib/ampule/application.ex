defmodule Ampule.Application do
  @moduledoc false
  # What Ampule keeps running: the storage of the programs that runners share.
  # The functions of Ampule need none of it. It is here for Ampule.Runner.

  use Application

  alias Ampule.Runner.Programs

  # The table of the storage belongs to the process that runs this function,
  # which is there for as long as the application is. So what is stored, and
  # who uses it, is known still when the process of the storage was started
  # anew.
  @impl true
  def start(_type, _args) do
    :ok = Programs.table()
    Supervisor.start_link([Programs], strategy: :one_for_one, name: __MODULE__)
  end
end
