defmodule Order.Redact do
  @moduledoc """
  Keeps the broker password out of the log lines that `order` writes about its
  connections to the broker.
  """

  @doc "The password in the userinfo of the AMQP `url`, decoded, or `nil` when it has none."
  @spec password(String.t() | nil) :: String.t() | nil
  def password(nil), do: nil

  def password(url) when is_binary(url) do
    with %URI{userinfo: userinfo} when is_binary(userinfo) <- URI.parse(url),
         [_user, password] <- String.split(userinfo, ":", parts: 2),
         true <- password != "" do
      URI.decode(password)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  Renders `reason` for a log line, with `password` replaced by `[redacted]`
  in its decoded and its URL-encoded forms.
  """
  @spec redact(term(), String.t() | nil) :: String.t()
  def redact(reason, password) do
    text = if is_binary(reason), do: reason, else: inspect(reason)

    case password do
      nil ->
        text

      password ->
        text
        |> String.replace(password, "[redacted]")
        |> String.replace(URI.encode_www_form(password), "[redacted]")
        |> String.replace(URI.encode(password, &URI.char_unreserved?/1), "[redacted]")
    end
  end
end
