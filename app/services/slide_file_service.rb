class SlideFileService
  def initialize(slide)
    @slide = slide
  end

  # バケットは全テナントで共有しているので、ほかのテナントが同じキーを使っていれば消さない
  def delete_files
    return if SlideHub::SlideKeyUsage.in_use_by_other_tenant?(@slide.object_key)

    CloudConfig.provider.delete_slide(@slide.object_key)
    CloudConfig.provider.delete_generated_files(@slide.object_key)
  end
end
