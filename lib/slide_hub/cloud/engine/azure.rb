require 'json'
require 'azure/storage/blob'
require 'azure/storage/queue'
require 'azure/storage/common/core/auth/shared_access_signature'

module SlideHub
  module Cloud
    module Engine
      class Azure
        # エンジンの設定（バケット名やキューなど）。configure の中で値を入れる
        class Config
          ATTRIBUTES = %i[
            bucket_name
            image_bucket_name
            cdn_base_url
            queue_name
            azure_storage_access_key
            azure_storage_account_name
          ].freeze

          attr_accessor(*ATTRIBUTES)

          def to_h
            ATTRIBUTES.to_h { |name| [name, public_send(name)] }
          end
        end

        def self.configure(&)
          yield config
          # ::Azure.config.storage_account_name = @config.azure_storage_account_name
          # ::Azure.config.storage_access_key = @config.azure_storage_access_key
        end

        def self.config
          @config ||= Config.new
        end

        def self.queue_endpoint
          "https://#{@config.azure_storage_account_name}.queue.core.windows.net/"
        end

        def self.resource_endpoint
          return "#{@config.cdn_base_url}/#{@config.image_bucket_name}" if @config.cdn_base_url.present?

          "https://#{@config.azure_storage_account_name}.blob.core.windows.net/#{@config.image_bucket_name}"
        end

        def self.upload_endpoint
          "https://#{@config.azure_storage_account_name}.blob.core.windows.net/#{@config.bucket_name}"
        end

        def self.create_qs
          ::Azure::Storage::Queue::QueueService.create(
            storage_account_name: @config.azure_storage_account_name,
            storage_access_key: @config.azure_storage_access_key,
          )
        end

        # FIXME
        def self.send_message(message)
          qs = create_qs
          qs.create_message(@config.queue_name, message)
        end

        def self.receive_message(max_number = 10)
          qs = create_qs
          response = qs.list_messages(@config.queue_name, 600, { number_of_messages: max_number })
          # see http://www.rubydoc.info/github/Azure/azure-sdk-for-ruby/Azure%2FQueue%2FQueueService%3Alist_messages
          # it returns a list of Azure::Entity::Queue::Message instances
          # http://www.rubydoc.info/github/Azure/azure-sdk-for-ruby/Azure/Queue/Message
          result = SlideHub::Cloud::Queue::Response.new
          unless !response || response.count.zero?
            response.each do |msg|
              result.add_message(msg.id, msg.message_text, msg.pop_receipt)
            end
          end
          result
        end

        # FIXME
        def self.delete_message(message_object)
          qs = create_qs
          qs.create_queue(@config.queue_name)
          qs.delete_message(@config.queue_name, message_object.id, message_object.handle)
        end

        # キューに残っているメッセージのおおよその件数（処理中のものも含む概算）。取得できなければ nil
        def self.queue_length
          approximate_message_count, _metadata = create_qs.get_queue_metadata(@config.queue_name)
          approximate_message_count.to_i
        rescue StandardError
          nil
        end

        def self.batch_delete(entries)
          result = true
          entries.each do |entry|
            result = self.delete_message(entry)
          end
          result
        end

        ## Blob
        def self.create_bs
          ::Azure::Storage::Blob::BlobService.create(
            storage_account_name: @config.azure_storage_account_name,
            storage_access_key: @config.azure_storage_access_key,
          )
        end

        def self.upload_files(container, files, prefix)
          bs = create_bs
          files.each do |file|
            next unless File.exist?(file)

            content = File.binread(file)
            require 'mime/types'
            content_type = MIME::Types.type_for(File.extname(file))[0].to_s
            bs.create_block_blob(container, "#{prefix}/#{File.basename(file)}", content, { content_type: content_type })
          end
        end

        def self.get_file_list(container, prefix)
          bs = create_bs
          resp = bs.list_blobs(container, { prefix: prefix, max_results: 1000 })
          files = []
          resp.each do |blob|
            files.push({ key: blob.name })
          end
          files
        end

        def self.save_file(container, key, destination)
          bs = create_bs
          _blob, content = bs.get_blob(container, key)
          File.binwrite(destination, content)
          true
        rescue StandardError
          false
        end

        # ファイルが無いと確かめられたときだけ true。通信の失敗など、わからないときは false
        def self.file_missing?(container, key)
          create_bs.get_blob_properties(container, key)
          false
        rescue ::Azure::Core::Http::HTTPError => e
          e.status_code == 404
        rescue StandardError
          false
        end

        # 元のファイルはキーそのものの名前で置いてある。前方一致で探すと、同じ文字で始まるほかのキーまで消してしまう
        def self.delete_slide(key)
          if key.empty? || key.include?('/')
            return false
          end

          create_bs.delete_blob(@config.bucket_name, key)
          true
        rescue ::Azure::Core::Http::HTTPError => e
          # もう無いファイルは、消せたものとして扱う
          raise unless e.status_code == 404

          true
        end

        # 変換後のファイルは「キー/」の下に置いてある。末尾の / がないと、同じ文字で始まるほかのキーまで消してしまう
        def self.delete_generated_files(key)
          if key.empty? || key.include?('/')
            return false
          end

          files = self.get_file_list(@config.image_bucket_name, "#{key}/")
          self.delete_files(@config.image_bucket_name, files)
          true
        end

        # 元のファイルを、同じコンテナの別のキーにコピーする（再変換で新しいキーに移すとき）
        # Azure のコピーは非同期で終わることがあるので、終わるまで待つ（このあと元のファイルを消すため）
        def self.copy_slide(from_key, to_key, timeout: 300)
          bs = create_bs
          _copy_id, status = bs.copy_blob(@config.bucket_name, to_key, @config.bucket_name, from_key)
          deadline = Time.zone.now + timeout
          while status == 'pending'
            raise "Copying #{from_key} to #{to_key} did not finish in #{timeout} seconds" if Time.zone.now > deadline

            sleep 2
            status = bs.get_blob_properties(@config.bucket_name, to_key).properties[:copy_status]
          end
          raise "Copying #{from_key} to #{to_key} failed (#{status})" unless status == 'success'

          true
        end

        def self.get_slide_download_url(key)
          self.get_download_url(@config.bucket_name, key)
        end

        def self.delete_files(container, files)
          bs = create_bs
          files.each do |file|
            bs.delete_blob(container, file[:key])
          end
        end

        # `container` is only for duck typing
        # :reek:UnusedParameters
        def self.get_download_url(container, key)
          self.generate_sas_url(key)
        end

        def self.generate_sas_url(blob_name)
          permissions = 'rw'

          start_time = Time.zone.now - 10
          expiration_time = Time.zone.now + 1800
          bs = create_bs
          uri = bs.generate_uri Addressable::URI.escape("#{@config.bucket_name}/#{blob_name}"), {}
          uri.scheme = 'https'

          signer = ::Azure::Storage::Common::Core::Auth::SharedAccessSignature.new(
            @config.azure_storage_account_name,
            @config.azure_storage_access_key,
          )

          signer.signed_uri(
            uri,
            false,
            service: 'b',
            permissions: permissions,
            start: start_time.utc.iso8601,
            expiry: expiration_time.utc.iso8601,
          ).to_s
        end
      end
    end
  end
end
