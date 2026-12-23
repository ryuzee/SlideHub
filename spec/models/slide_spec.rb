require 'rails_helper'

describe 'Slide' do
  let!(:default_user) { create(:default_user) }
  let!(:default_category) { create(:default_category) }
  let!(:success_data) do { user_id: default_user.id, name: 'dummy', description: 'dummy', object_key: 'd' * 32, category_id: default_category.id } end

  before do
    CloudConfig.provider = SlideHub::Cloud::Engine::Aws
    CloudHelpers.switch_to_aws
  end

  describe 'Creating "Slide" model' do
    it 'is valid with user_id, name, description, object_key and category' do
      slide = Slide.new(success_data)
      expect(slide.valid?).to eq(true)
    end

    it 'is invalid without name' do
      data = success_data.dup
      data.delete(:name)
      slide = Slide.new(data)
      expect(slide.valid?).to eq(false)
    end

    it 'is invalid without description' do
      data = success_data.dup
      data.delete(:description)
      slide = Slide.new(data)
      expect(slide.valid?).to eq(false)
    end

    it 'is invalid without object_key' do
      data = success_data.dup
      data.delete(:object_key)
      slide = Slide.new(data)
      expect(slide.valid?).to eq(false)
    end

    it 'accepts only a key in the form that generate_object_key makes' do
      expect(Slide.new(success_data.merge(object_key: Slide.generate_object_key))).to be_valid
      ['0', 'a' * 31, 'a' * 33, 'A' * 32, 'g' * 32, "#{'a' * 32}/", "#{'a' * 32}\n"].each do |key|
        slide = Slide.new(success_data.merge(object_key: key))
        expect(slide).not_to be_valid, "#{key.inspect} was accepted"
        expect(slide.errors).to include(:object_key)
      end
    end

    it 'lets an existing slide with an old key be edited as long as the key stays the same' do
      slide = create(:slide)
      slide.update_column(:object_key, 'oldkey')
      slide = Slide.find(slide.id)
      expect(slide.update(name: 'Renamed')).to eq(true)
      expect(slide.update(object_key: 'old')).to eq(false)
    end

    it 'is invalid without category' do
      data = success_data.dup
      data.delete(:category_id)
      slide = Slide.new(data)
      expect(slide.valid?).to eq(false)
    end

    it 'is invalid without user' do
      data = success_data.dup
      data.delete(:user_id)
      slide = Slide.new(data)
      expect(slide.valid?).to eq(false)
    end

    # belongs_to は必須（Rails の標準）。番号だけあっても、そのカテゴリーや投稿者がいなければ保存しない
    it 'is invalid with a category that does not exist' do
      slide = Slide.new(success_data.merge(category_id: 0))
      expect(slide.valid?).to eq(false)
      expect(slide.errors).to include(:category)
    end

    it 'is invalid with a user that does not exist' do
      slide = Slide.new(success_data.merge(user_id: 0))
      expect(slide.valid?).to eq(false)
      expect(slide.errors).to include(:user)
    end
  end

  describe 'Method "update_after_convert"' do
    it 'updates the convert status to "converted"' do
      slide = FactoryBot.create(:slide)
      object_key = Slide.find(slide.id).object_key
      Slide.update_after_convert(object_key, 'pdf', 100)
      expect(Slide.find(slide.id).convert_status).to eq('converted')
      expect(Slide.find(slide.id).extension).to eq('.pdf')
      expect(Slide.find(slide.id).num_of_pages).to eq(100)
    end

    it 'does not do anything' do
      status = Slide.update_after_convert('aaa', 'pdf', 100)
      expect(status).to eq(false)
    end

    it 'switches the slide to the new key after reconversion' do
      slide = FactoryBot.create(:slide)
      Slide.update_after_convert(slide.object_key, 'pdf', 12, new_object_key: 'a' * 32)
      saved = Slide.find(slide.id)
      expect(saved.object_key).to eq('a' * 32)
      expect(saved.convert_status).to eq('converted')
      expect(saved.num_of_pages).to eq(12)
    end

    it 'keeps the image format of a slide converted before, unless a new one is given' do
      slide = FactoryBot.create(:slide)
      Slide.update_after_convert(slide.object_key, 'pdf', 3)
      expect(Slide.find(slide.id).image_format).to eq('jpg')
      Slide.update_after_convert(slide.object_key, 'pdf', 3, image_format: 'webp')
      expect(Slide.find(slide.id).image_format).to eq('webp')
    end
  end

  describe 'Method "generate_object_key"' do
    it 'returns a different 32 character key each time' do
      key = Slide.generate_object_key
      expect(key).to match(/\A[0-9a-f]{32}\z/)
      expect(Slide.generate_object_key).not_to eq(key)
    end
  end

  describe 'Method "record_access"' do
    it 'increments page_view"' do
      slide = FactoryBot.create(:slide)
      page_view = slide.page_view
      total_view = slide.total_view
      slide.record_access(:page_view)
      expect(Slide.find(slide.id).page_view).to eq(page_view + 1)
      expect(Slide.find(slide.id).total_view).to eq(total_view + 1)
    end

    it 'increments embedded_view' do
      slide = FactoryBot.create(:slide)
      embedded_view = slide.embedded_view
      total_view = slide.total_view
      slide.record_access(:embedded_view)
      expect(Slide.find(slide.id).embedded_view).to eq(embedded_view + 1)
      expect(Slide.find(slide.id).total_view).to eq(total_view + 1)
    end
  end
end
