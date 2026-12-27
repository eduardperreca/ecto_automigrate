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

defmodule Sample.Review do
  use Ecto.Schema

  schema "reviews" do
    belongs_to :user, Sample.User
    field :stars, :integer
  end
end

defmodule Sample.Customer do
  use Ecto.Schema

  @schema_prefix "billing"
  schema "customers" do
    field :name, :string
  end
end

defmodule Sample.Invoice do
  use Ecto.Schema

  @schema_prefix "billing"
  schema "invoices" do
    field :total, :decimal
    belongs_to :customer, Sample.Customer
  end
end

defmodule Sample.ReportView do
  use Ecto.Schema

  schema "report_view" do
    field :total, :decimal
  end
end
