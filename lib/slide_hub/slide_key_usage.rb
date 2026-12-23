module SlideHub
  # キー（フォルダ）が、どのテナントのスライドで使われているかを調べる。
  # バケットは全テナントで共有しているので、ファイルを消す前に、ほかのテナントも見る必要がある
  module SlideKeyUsage
    def self.in_use?(key)
      Slide.key_exist?(key) || in_use_by_other_tenant?(key)
    end

    # 今のテナント以外（既定のデータベースも含む）で使われていれば true
    def self.in_use_by_other_tenant?(key)
      return false unless SlideHub::EnvUtil.fetch('MULTI_TENANT', false) == '1'

      others = [Apartment::Tenant.default_tenant, *Tenant.pluck(:name)].uniq - [Apartment::Tenant.current]
      others.any? do |tenant|
        Apartment::Tenant.switch(tenant) { Slide.key_exist?(key) }
      end
    end
  end
end
