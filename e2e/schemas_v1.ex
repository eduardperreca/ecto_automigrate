defmodule Sample.User do
  use Ecto.Schema

  schema "users" do
    field :email, :string
    field :role, Ecto.Enum, values: [:admin, :member]
    field :score, :integer
    timestamps(type: :utc_datetime)
  end
end

defmodule Sample.Tag do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "tags" do
    field :name, :string
  end
end

defmodule Sample.Post do
  use Ecto.Schema

  schema "posts" do
    field :title, :string
    field :body, :string
    belongs_to :user, Sample.User
    many_to_many :tags, Sample.Tag, join_through: "posts_tags"
    timestamps()
  end
end
