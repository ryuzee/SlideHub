require 'net/http'
require 'uri'
require 'json'
require 'securerandom'
# == Schema Information
#
# Table name: slides
#
#  id             :integer          not null, primary key
#  comments_count :integer          default(0), not null
#  convert_status :integer          default("unconverted")
#  description    :text(65535)      not null
#  download_count :integer          default(0), not null
#  downloadable   :boolean          default(FALSE), not null
#  embedded_view  :integer          default(0), not null
#  extension      :string(10)       default(""), not null
#  name           :string(255)      not null
#  num_of_pages   :integer          default(0)
#  object_key     :string(255)      default("")
#  page_view      :integer          default(0)
#  private        :boolean          default(FALSE), not null
#  total_view     :integer          default(0), not null
#  created_at     :datetime         not null
#  updated_at     :datetime
#  category_id    :integer          not null
#  user_id        :integer          not null
#
class Slide < ApplicationRecord
  OBJECT_KEY_FORMAT = /\A[0-9a-f]{32}\z/

  include WebResource
  belongs_to :user
  delegate :username, to: :user, prefix: true
  delegate :display_name, to: :user, prefix: true
  delegate :twitter_account, to: :user, prefix: true
  counter_culture :user
  belongs_to :category
  delegate :name, to: :category, prefix: true
  has_many :comments, dependent: :delete_all
  acts_as_taggable
  validates :user_id, presence: true
  validates :name, presence: true
  validates :name, length: { maximum: 255 }
  validates :description, presence: true
  validates :description, length: { maximum: 2048 }
  validates :object_key, presence: true
  validates :object_key, uniqueness: true
  # generate_object_key で作る形だけを受け付ける。前からあるスライドを編集できるよう、キーが変わるときだけ調べる
  validates :object_key, format: { with: OBJECT_KEY_FORMAT }, allow_blank: true, if: :object_key_changed?
  validates :category_id, presence: true
  # validates :category_id, :presence => true, :inclusion => { :in => Category.all.map(&:id) }

  attribute :convert_status, :integer
  enum :convert_status, { unconverted: 0, converted: 100, convert_error: -1 }

  scope :published, -> { where('convert_status = ? and private != 1', convert_statuses[:converted]) }
  scope :failed, -> { where('convert_status != ?', convert_statuses[:converted]) }
  scope :latest, -> { order('created_at desc') }
  scope :popular, -> { order('total_view desc') }
  scope :category, ->(category_id) { where('category_id = ?', category_id) }
  scope :owner, ->(user_id) { where('user_id = ?', user_id) }

  # 検索・並べ替えに使ってよい項目。auth_object が :admin のとき（管理画面）はすべて、
  # それ以外（公開の検索や統計）は画面にある項目だけにする。投稿者についても名前でしか検索させない
  PUBLIC_RANSACKABLE_ATTRIBUTES = %w[
    name description created_at updated_at tag_search category_id
    convert_status page_view embedded_view download_count total_view
  ].freeze

  def self.ransackable_associations(auth_object = nil)
    return %w[base_tags category comments tag_taggings taggings tags user] if auth_object == :admin

    %w[user]
  end

  def record_access(access_type)
    increment!(:page_view).increment!(:total_view) if access_type == :page_view
    increment!(:embedded_view).increment!(:total_view) if access_type == :embedded_view
  end

  def self.ransackable_attributes(auth_object = nil)
    return (column_names + ['tag_search']) + _ransackers.keys if auth_object == :admin

    PUBLIC_RANSACKABLE_ATTRIBUTES
  end

  def self.key_exist?(key)
    Slide.where('slides.object_key = ?', key).count.positive?
  end

  # スライドのファイルを置くフォルダ（キー）の名前。ファイルの差し替えや再変換のたびに新しく振り、
  # URL を変えることで、CDN やブラウザに残った古い画像が表示されないようにする
  def self.generate_object_key
    Digest::MD5.hexdigest(SecureRandom.hex + Time.zone.now.strftime('%Y%m%d%H%M%S'))
  end

  # new_object_key を渡すと、変換後のファイルを置いた新しいキーに切り替える（再変換）
  def self.update_after_convert(object_key, file_type, num_of_pages, new_object_key: nil, image_format: nil)
    slide = Slide.find_by(object_key: object_key)
    if slide
      slide.convert_status = :converted
      slide.object_key = new_object_key if new_object_key.present?
      slide.extension = ".#{file_type}"
      slide.num_of_pages = num_of_pages
      slide.image_format = image_format if image_format.present?
      slide.save
    else
      logger.info('There is no slide in this database...')
      false
    end
  end

  def pages
    @pages ||= SlidePages.new(object_key, num_of_pages, image_format)
  end

  def transcript
    @transcript ||= Transcript.new(object_key)
  end

  def thumbnail
    @thumbnail ||= Thumbnail.new(object_key, image_format)
  end
end
