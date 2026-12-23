require 'rails_helper'

RSpec.describe SlideHub::SlideKeyUsage do
  let(:slide) { create(:slide) }

  def stub_multi_tenant(value)
    allow(SlideHub::EnvUtil).to receive(:fetch).and_call_original
    allow(SlideHub::EnvUtil).to receive(:fetch).with('MULTI_TENANT', false).and_return(value)
  end

  it 'looks only at the current database when multi tenancy is off' do
    stub_multi_tenant('0')
    expect(Apartment::Tenant).not_to receive(:switch)
    expect(described_class.in_use?(slide.object_key)).to be(true)
    expect(described_class.in_use?('unused')).to be(false)
    expect(described_class.in_use_by_other_tenant?(slide.object_key)).to be(false)
  end

  describe 'with multi tenancy' do
    before do
      stub_multi_tenant('1')
      allow(Tenant).to receive(:pluck).with(:name).and_return(%w[tenant1 tenant2])
      allow(Apartment::Tenant).to receive_messages(default_tenant: 'main', current: 'tenant1')
    end

    it 'looks at the default database and the other tenants, but not at the current one' do
      looked = []
      allow(Apartment::Tenant).to receive(:switch) do |name, &block|
        looked << name
        block.call
      end
      expect(described_class.in_use_by_other_tenant?('unused')).to be(false)
      expect(looked).to eq(%w[main tenant2])
      expect(described_class.in_use_by_other_tenant?(slide.object_key)).to be(true)
    end

    it 'keeps the files of a deleted slide while another tenant uses the same key' do
      allow(Apartment::Tenant).to receive(:switch).and_yield
      expect(CloudConfig.provider).not_to receive(:delete_slide)
      expect(CloudConfig.provider).not_to receive(:delete_generated_files)
      SlideFileService.new(slide).delete_files
    end
  end
end
