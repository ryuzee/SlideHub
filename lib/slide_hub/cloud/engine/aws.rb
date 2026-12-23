module SlideHub
  module Cloud
    module Engine
      class Aws
        # エンジンの設定（バケット名やキューなど）。configure の中で値を入れる
        class Config
          ATTRIBUTES = %i[
            bucket_name
            image_bucket_name
            use_s3_static_hosting
            region
            cdn_base_url
            sqs_url
            aws_access_id
            aws_secret_key
          ].freeze

          attr_accessor(*ATTRIBUTES)

          def to_h
            ATTRIBUTES.to_h { |name| [name, public_send(name)] }
          end
        end

        def self.configure(&)
          yield config

          if self.configured?
            ::Aws.config.update({
              region: @config.region,
              credentials: ::Aws::Credentials.new(@config.aws_access_id, @config.aws_secret_key),
            })
          else
            ::Aws.config.update({
              region: @config.region,
            })
          end
        end

        def self.config
          @config ||= Config.new
        end

        def self.configured?
          return false unless defined? @config.aws_access_id
          return false unless defined? @config.aws_secret_key
          return false if @config.aws_access_id.blank?
          return false if @config.aws_secret_key.blank?

          true
        end

        def self.resource_endpoint
          return @config.cdn_base_url if @config.cdn_base_url.present?

          if @config.use_s3_static_hosting == '1'
            "http://#{@config.image_bucket_name}"
          elsif @config.region == 'us-east-1'
            "https://#{@config.image_bucket_name}.s3.amazonaws.com"
          else
            "https://#{@config.image_bucket_name}.s3-#{@config.region}.amazonaws.com"
          end
        end

        def self.upload_endpoint
          if @config.region == 'us-east-1'
            "https://#{@config.bucket_name}.s3.amazonaws.com"
          else
            "https://#{@config.bucket_name}.s3-#{@config.region}.amazonaws.com"
          end
        end

        def self.s3_host_name
          if @config.region == 'us-east-1'
            's3.amazonaws.com'
          else
            "s3-#{@config.region}.amazonaws.com"
          end
        end

        ## SQS
        def self.sqs
          @sqs ||= ::Aws::SQS::Client.new(region: @config.region)
        end

        def self.send_message(message)
          self.sqs.send_message({
            queue_url: @config.sqs_url,
            message_body: message,
          })
        end

        def self.receive_message(max_number = 10)
          response = self.sqs.receive_message(queue_url: @config.sqs_url, visibility_timeout: 600, max_number_of_messages: max_number)
          # see http://docs.aws.amazon.com/sdkforruby/api/Aws/SQS/Client.html#receive_message-instance_method
          result = SlideHub::Cloud::Queue::Response.new
          unless !response || !response.respond_to?(:messages) || response.messages.count.zero?
            response.messages.each do |msg|
              result.add_message(msg.message_id, msg.body, msg.receipt_handle)
            end
          end
          result
        end

        def self.delete_message(message_object)
          self.sqs.delete_message({
            queue_url: @config.sqs_url,
            receipt_handle: message_object.handle,
          })
        end

        # キューに残っているメッセージのおおよその件数（SQS の値は概算）。取得できなければ nil
        def self.queue_length
          attributes = self.sqs.get_queue_attributes(
            queue_url: @config.sqs_url,
            attribute_names: %w[ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible],
          ).attributes
          attributes['ApproximateNumberOfMessages'].to_i + attributes['ApproximateNumberOfMessagesNotVisible'].to_i
        rescue StandardError
          nil
        end

        def self.batch_delete(entries)
          # self.sqs.delete_message_batch(queue_url: @config.sqs_url, entries: entries)
          result = true
          entries.each do |entry|
            result = self.delete_message(entry)
          end
          result
        end

        # S3
        # Content-Type は拡張子から決める。指定しないと S3 は application/octet-stream で配信し、
        # ブラウザが CSS などを読み込まない
        def self.upload_files(bucket, files, prefix)
          require 'mime/types'
          files.each do |file|
            next unless File.exist?(file)

            content_type = MIME::Types.type_for(File.extname(file))[0].to_s.presence || 'application/octet-stream'
            ::Aws::S3::Client.new(region: @config.region).put_object(
              bucket: bucket,
              key: "#{prefix}/#{File.basename(file)}",
              body: File.binread(file),
              content_type: content_type,
              acl: 'public-read',
              storage_class: 'REDUCED_REDUNDANCY',
            )
          end
        end

        def self.get_file_list(bucket, prefix)
          resp = ::Aws::S3::Client.new(region: @config.region).list_objects({
            bucket: bucket,
            max_keys: 1000,
            prefix: prefix,
          })
          files = []
          resp.contents.each do |file|
            files.push({ key: file.key })
          end
          files
        end

        def self.save_file(bucket, key, destination)
          ::Aws::S3::Client.new(region: @config.region).get_object(
            response_target: destination,
            bucket: bucket,
            key: key,
          )
          true
        rescue StandardError
          false
        end

        # ファイルが無いと確かめられたときだけ true。通信の失敗など、わからないときは false
        def self.file_missing?(bucket, key)
          ::Aws::S3::Client.new(region: @config.region).head_object(bucket: bucket, key: key)
          false
        rescue ::Aws::S3::Errors::NotFound, ::Aws::S3::Errors::NoSuchKey
          true
        rescue StandardError
          false
        end

        # 元のファイルはキーそのものの名前で置いてある。前方一致で探すと、同じ文字で始まるほかのキーまで消してしまう
        def self.delete_slide(key)
          if key.empty? || key.include?('/')
            return false
          end

          self.delete_files(@config.bucket_name, [{ key: key }])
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

        # 元のファイルを、同じバケットの別のキーにコピーする（再変換で新しいキーに移すとき）
        def self.copy_slide(from_key, to_key)
          ::Aws::S3::Client.new(region: @config.region).copy_object(
            bucket: @config.bucket_name,
            copy_source: "#{@config.bucket_name}/#{from_key}",
            key: to_key,
            acl: 'public-read',
          )
          true
        end

        def self.get_slide_download_url(key)
          self.get_download_url(@config.bucket_name, key)
        end

        def self.delete_files(bucket, files)
          ::Aws::S3::Client.new(region: @config.region).delete_objects({
            bucket: bucket,
            delete: {
              objects: files,
              quiet: true,
            },
          }) unless files.empty?
        end

        def self.get_download_url(bucket, key)
          signer = ::Aws::S3::Presigner.new(client: ::Aws::S3::Client.new(region: @config.region))
          signer.presigned_url(:get_object, bucket: bucket, key: key)
        end

        def self.create_policy(key)
          base_time = Time.zone.now.in_time_zone('UTC')
          self.create_policy_proc(base_time, key)
        end

        # :reek:UncommunicativeVariableName
        def self.create_policy_proc(base_time, key)
          if @config.aws_access_id.present? && @config.aws_secret_key.present?
            access_id = @config.aws_access_id
            secret_key = @config.aws_secret_key
            security_token = ''
          else
            # EC2 のインスタンスロールなど、AWS SDK の既定の方法で得た認証情報を使う
            credential = ::Aws::S3::Client.new(region: @config.region).config.credentials.credentials
            access_id = credential.access_key_id
            secret_key = credential.secret_access_key
            security_token = credential.session_token
          end

          self.populate_policy(base_time, access_id, secret_key, security_token, key)
        end

        def self.populate_policy(base_time, access_id, secret_key, security_token, key)
          region = @config.region
          date_ymd = base_time.gmtime.strftime('%Y%m%d')
          date_gm = base_time.gmtime.strftime('%Y%m%dT%H%M%SZ')
          acl = 'public-read'
          credential = "#{access_id}/#{date_ymd}/#{region}/s3/aws4_request"

          # 1. Create a policy using UTF-8 encoding.
          policy = JSON.generate(self.upload_policy_document(base_time, acl, credential, date_gm, security_token, key))
          # 2. Convert the UTF-8-encoded policy to Base64. The result is the string to sign.
          base64_policy = Base64.strict_encode64(policy)
          # 3. Create the signature as an HMAC-SHA256 hash of the string to sign.
          # https://github.com/aws/aws-sdk-php/blob/00c4d18d666d2da44814daca48deb33e20cc4d3c/src/Aws/Common/Signature/SignatureV4.php
          signinkey = self.get_signing_key(date_ymd, region, 's3', secret_key)
          signature = OpenSSL::HMAC.hexdigest('sha256', signinkey, base64_policy)

          {
            'access_id' => access_id,
            'base64_policy' => base64_policy,
            'date_ymd' => date_ymd,
            'date_gm' => date_gm,
            'acl' => acl,
            'security_token' => security_token,
            'signature' => signature,
            'success_action_status' => '201',
          }
        end

        # ブラウザから S3 へ直接アップロードするときのポリシー（2 時間有効）。
        # 渡したキーにだけアップロードできる。
        # This includes custom meta data named "x-amz-meta-title" for example
        # :reek:LongParameterList
        def self.upload_policy_document(base_time, acl, credential, date_gm, security_token, key)
          conditions = [
            { 'bucket' => @config.bucket_name },
            { 'key' => key },
            { 'acl' => acl },
            { 'success_action_status' => '201' },
            ['starts-with', '$Content-Type', 'application/octetstream'],
            { 'x-amz-meta-uuid' => '14365123651274' },
            ['starts-with', '$x-amz-meta-tag', ''],
            { 'x-amz-credential' => credential },
            { 'x-amz-algorithm' => 'AWS4-HMAC-SHA256' },
            { 'x-amz-date' => date_gm },
          ]
          conditions.push({ 'x-amz-security-token' => security_token }) if security_token.present?

          expires = (base_time + (60 * 120)).gmtime.strftime('%Y-%m-%dT%H:%M:%SZ')
          { 'expiration' => expires, 'conditions' => conditions }
        end

        # get several key for AWS API.
        # @param string $shortdate
        # @param string $region
        # @param string $service
        # @param string $secretkey
        # @return tring
        def self.get_signing_key(shortdate, region, service, secretkey)
          datekey = OpenSSL::HMAC.digest('sha256', "AWS4#{secretkey}", shortdate)
          regionkey = OpenSSL::HMAC.digest('sha256', datekey, region)
          servicekey = OpenSSL::HMAC.digest('sha256', regionkey, service)
          OpenSSL::HMAC.digest('sha256', servicekey, 'aws4_request')
        end
      end
    end
  end
end
