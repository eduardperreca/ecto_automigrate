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
    many_to_many :tags, Sample.Label, join_through: "posts_tags", join_keys: [post_id: :id, tag_id: :id]
    timestamps()
  end
end

defmodule Sample.Label do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "labels" do
    field :name, :string
  end
end

defmodule Sample.Comment do
  use Ecto.Schema

  schema "comments" do
    field :body, :string
    belongs_to :post, Sample.Post
  end
end

defmodule Sample.Review do
  use Ecto.Schema

  schema "reviews" do
    belongs_to :author, Sample.User
    # v3: belongs_to :user, Sample.User
    field :rating, :float
  end
end

defmodule Sample.Customer do
  use Ecto.Schema

  @schema_prefix "billing"
  schema "customers" do
    field :name, :string
    field :email, :string
  end
end

defmodule Sample.Bill do
  use Ecto.Schema

  @schema_prefix "billing"
  schema "bills" do
    field :total, :decimal
    belongs_to :customer, Sample.Customer
    field :paid_at, :utc_datetime
  end
end

defmodule Sample.ReportView do
  use Ecto.Schema

  schema "report_view" do
    field :total, :decimal
  end
end
