defmodule MyPBX.Numbers do
  @moduledoc false
  # The code of the host behind the command national of MyPBX.Dialplan.

  @doc "The national form of a Dutch phone number."
  @spec national(String.t()) :: String.t()
  def national("+31" <> rest), do: "0" <> rest
  def national(number), do: number
end

defmodule MyPBX.Dialplan do
  @moduledoc ~S"""
  The dialect of section 4.1 of the design document, as it stands there.

  One line is added: the `SIP.URI` of the tests keeps its parameters in a struct of
  their own, which a dialect has to share as well.
  """
  use Ampule.Dialect

  context caller: text, destination: text

  entry route(name :: text)

  expose SIP.URI, build: true, check: &SIP.URI.validate/1
  expose SIP.Params, build: true, check: &SIP.Params.validate/1

  @doc "The caller hung up."
  defevent hangup(cause :: atom)

  @doc "Looks up where a user can be reached."
  defeffect lookup(user :: text(max: 64)) :: SIP.URI.t() | nil

  @doc "Rings a destination and waits for the outcome."
  defeffect ring(uri :: SIP.URI.t(), opts :: [timeout: 1..120] \\ []) ::
              :answered | :busy | :no_answer

  @doc "Connects the caller to a destination that answered."
  defeffect bridge(uri :: SIP.URI.t()) :: :ok

  @doc "Sends the caller to a voicemail box."
  defeffect voicemail(box :: text(max: 64)) :: :ok

  @doc "Refuses the call."
  defeffect reject(cause :: :busy | :unallocated_number) :: :ok

  @doc "Writes a line to the call log."
  defeffect log(line :: text(max: 500)) :: :ok, quota: 100

  @doc "The national form of a phone number."
  defcommand national(number :: text(max: 32)) :: text do
    MyPBX.Numbers.national(number)
  end
end
