defmodule Sample.User do
  use Ecto.Schema

  schema "users" do
    field :email, :string
    field :role, Ecto.Enum, values: [:admin, :member]
    field :score, :float
    timestamps(type: :utc_datetime)
  end
end

defmodule Sample.Post do
  use Ecto.Schema

  schema "posts" do
    field :title, :string
    field :content, :string
    field :views, :integer
    belongs_to :user, Sample.User
    timestamps()
  end
end

defmodule Sample.Comment do
  use Ecto.Schema

  schema "comments" do
    field :body, :string
    belongs_to :post, Sample.Post
  end
end
