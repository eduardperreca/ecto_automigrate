defmodule Sample.Repo do
  use Ecto.Repo,
    otp_app: :sample,
    adapter: Application.compile_env(:sample, :adapter, Ecto.Adapters.Postgres)
end
