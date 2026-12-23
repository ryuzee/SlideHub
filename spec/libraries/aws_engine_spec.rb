require 'rails_helper'
require 'digest/md5'

module Aws
  module SQS
    class DummyClient
      def send_message(params = {}, options = {})
        nil
      end

      def receive_message(params = {})
        []
      end

      def delete_message(params = {})
        Seahorse::Client::Response.new
      end

      def delete_message_batch(params = {})
        Aws::SQS::Types::DeleteMessageBatchResult.new
      end
    end

    module Types
      class DummyReceiveMessageResult
        def initialize
          @msg = []
          @msg.push(DummyMessage.new)
        end

        def messages
          @msg
        end
      end

      class DummyMessage
        attr_accessor :receipt_handle
      end
    end
  end

  module S3
    class DummyClient
      def put_object(params = {}); end

      def get_object(params = {})
        filename = params[:response_target]
        File.binwrite(filename, 'hoge')
      end

      def delete_objects(params = {}); end

      def list_objects(params = {})
        Types::DummyListObjectOutput.new
      end
    end

    class DummyPresigner
      def presigned_url(param1, params = {})
        'https://signed.example.com'
      end
    end

    module Types
      class DummyListObjectOutput
        def initialize
          @contents = []
          obj = Aws::S3::Types::Object.new
          obj.key = 'hoge'
          @contents.push(obj)
        end

        attr_reader :contents
      end
    end
  end
end

describe 'SlideHub::Cloud::Engine::Aws' do
  before do
    SlideHub::Cloud::Engine::Aws.configure do |config|
      config.region = 'ap-northeast-1'
      config.aws_access_id = 'aws_access_id'
      config.aws_secret_key = 'aws_secret_key'
      config.bucket_name = 'my-bucket'
      config.image_bucket_name = 'my-image-bucket'
      config.sqs_url = 'https://www.ryuzee.com'
      config.use_s3_static_hosting = '0'
      config.cdn_base_url = ''
    end
  end

  describe 'resource_endpoint' do
    it 'return URL that includes image bucket name and region in Tokyo region' do
      expect(SlideHub::Cloud::Engine::Aws.resource_endpoint).to eq('https://my-image-bucket.s3-ap-northeast-1.amazonaws.com')
    end
    it 'return URL that includes image bucket name in us-east-1' do
      SlideHub::Cloud::Engine::Aws.configure do |config|
        config.region = 'us-east-1'
      end
      expect(SlideHub::Cloud::Engine::Aws.resource_endpoint).to eq('https://my-image-bucket.s3.amazonaws.com')
    end
    it 'return CDN URL' do
      SlideHub::Cloud::Engine::Aws.configure do |config|
        config.cdn_base_url = 'https://sushi.example.com'
      end
      expect(SlideHub::Cloud::Engine::Aws.resource_endpoint).to eq('https://sushi.example.com')
    end
    it 'return S3 bucket name when enabling static hosting (In this case, SSL can not be used.)' do
      SlideHub::Cloud::Engine::Aws.configure do |config|
        config.image_bucket_name = 'toro.example.com'
        config.use_s3_static_hosting = '1'
      end
      expect(SlideHub::Cloud::Engine::Aws.resource_endpoint).to eq('http://toro.example.com')
    end
  end

  describe 'upload_endpoint' do
    it 'return URL that includes bucket name and region in Tokyo region' do
      expect(SlideHub::Cloud::Engine::Aws.upload_endpoint).to eq('https://my-bucket.s3-ap-northeast-1.amazonaws.com')
    end
    it 'return URL that includes bucket name in us-east-1' do
      SlideHub::Cloud::Engine::Aws.configure do |config|
        config.region = 'us-east-1'
      end
      expect(SlideHub::Cloud::Engine::Aws.upload_endpoint).to eq('https://my-bucket.s3.amazonaws.com')
    end
  end

  describe 's3_host_name' do
    it 'return hostname that includes region in Tokyo region' do
      expect(SlideHub::Cloud::Engine::Aws.s3_host_name).to eq('s3-ap-northeast-1.amazonaws.com')
    end
    it 'return hostname that does not include region in us-east-1' do
      SlideHub::Cloud::Engine::Aws.configure do |config|
        config.region = 'us-east-1'
      end
      expect(SlideHub::Cloud::Engine::Aws.s3_host_name).to eq('s3.amazonaws.com')
    end
  end

  describe 'get_signing_key' do
    it 'returns true' do
      expected = 'a8a38db0c44e3f2b269d6468dbbb4c55'
      expect(Digest::MD5.hexdigest(SlideHub::Cloud::Engine::Aws.get_signing_key('20150101', 'ap-northeast-1', 's3', 'abcde'))).to eq(expected.to_s)
    end
  end

  describe 'create_policy_proc' do
    it 'returns policy' do
      base_time = Time.utc(2016, 1, 1, 23, 59, 59, 0)
      value = SlideHub::Cloud::Engine::Aws.create_policy_proc(base_time, 'a' * 32)
      expect(value['signature']).to eq('e9cc927f2a5a6e6511df39fa90071609eb7787015ce914e07174a727734a47ec')
      expect(value['date_ymd']).to eq('20160101')
      expect(value['date_gm']).to eq('20160101T235959Z')
      policy = JSON.parse(Base64.strict_decode64(value['base64_policy']))
      expect(policy['expiration']).to eq('2016-01-02T01:59:59Z')
      expected_conditions = [
        { 'bucket' => 'my-bucket' },
        { 'key' => 'a' * 32 },
        { 'acl' => 'public-read' },
        { 'success_action_status' => '201' },
        ['starts-with', '$Content-Type', 'application/octetstream'],
        { 'x-amz-meta-uuid' => '14365123651274' },
        ['starts-with', '$x-amz-meta-tag', ''],
        { 'x-amz-credential' => 'aws_access_id/20160101/ap-northeast-1/s3/aws4_request' },
        { 'x-amz-algorithm' => 'AWS4-HMAC-SHA256' },
        { 'x-amz-date' => '20160101T235959Z' },
      ]
      expect(policy['conditions']).to eq(expected_conditions)
    end
  end

  describe 'SQS' do
    before do
      allow(Aws::SQS::Client).to receive(:new).and_return(Aws::SQS::DummyClient.new)
    end

    it 'succeeds to send message' do
      expect(SlideHub::Cloud::Engine::Aws.send_message('hoge')).to eq(nil)
    end

    it 'succeeds to receive message' do
      expect(SlideHub::Cloud::Engine::Aws.receive_message(10).class.name).to eq('SlideHub::Cloud::Queue::Response')
    end

    it 'succeeds to delete message' do
      msg = SlideHub::Cloud::Queue::Message.new(1, 'text', 'handle')
      expect(SlideHub::Cloud::Engine::Aws.delete_message(msg).class.name).to eq('Seahorse::Client::Response')
    end

    it 'succeeds to delete messages all at once' do
      msg = []
      msg.push SlideHub::Cloud::Queue::Message.new(1, 'text', 'handle')
      expect(SlideHub::Cloud::Engine::Aws.batch_delete(msg).class.name).to eq('Seahorse::Client::Response')
    end
  end

  describe 'S3' do
    before do
      allow(Aws::S3::Client).to receive(:new).and_return(Aws::S3::DummyClient.new)
      allow(Aws::S3::Presigner).to receive(:new).and_return(Aws::S3::DummyPresigner.new)
    end

    it 'succeeds to upload files' do
      files = []
      Tempfile.create('foo') do |f|
        files.push(f.path)
        expect(SlideHub::Cloud::Engine::Aws.upload_files('container', files, 'test').class.name).to eq('Array')
      end
    end

    it 'uploads files with the content type of their extension' do
      client = Aws::S3::DummyClient.new
      allow(Aws::S3::Client).to receive(:new).and_return(client)
      expect(client).to receive(:put_object).with(hash_including(key: 'custom-files/custom.css', content_type: 'text/css'))
      Dir.mktmpdir do |dir|
        css = File.join(dir, 'custom.css')
        File.write(css, 'body {}')
        SlideHub::Cloud::Engine::Aws.upload_files('bucket', [css], 'custom-files')
      end
    end

    it 'succeeds to get file list' do
      expect(SlideHub::Cloud::Engine::Aws.get_file_list('container', 'prefix').class.name).to eq('Array')
    end

    it 'succeeds to save file' do
      Dir.mktmpdir do |dir|
        destination = "#{dir}/#{SecureRandom.hex}"
        expect(SlideHub::Cloud::Engine::Aws.save_file('container', 'key', destination)).to eq(true)
        expect(File.exist?(destination)).to eq(true)
        expect(SlideHub::Cloud::Engine::Aws.save_file('container', 'key', nil)).to eq(false)
      end
    end

    it 'succeeds to delete files and sildes' do
      expect(SlideHub::Cloud::Engine::Aws.delete_slide('')).to eq(false)
      expect(SlideHub::Cloud::Engine::Aws.delete_slide('hoge')).to eq(true)
      expect(SlideHub::Cloud::Engine::Aws.delete_generated_files('')).to eq(false)
      expect(SlideHub::Cloud::Engine::Aws.delete_generated_files('hoge')).to eq(true)
    end

    it 'deletes only the files of the given key, not those of keys that start with the same letters' do
      client = double('S3 client')
      allow(Aws::S3::Client).to receive(:new).and_return(client)
      expect(client).to receive(:delete_objects).with({ bucket: 'my-bucket', delete: { objects: [{ key: '0' }], quiet: true } })
      expect(SlideHub::Cloud::Engine::Aws.delete_slide('0')).to eq(true)

      listed = double(contents: [double(key: '0/slide-1.webp')])
      expect(client).to receive(:list_objects).with({ bucket: 'my-image-bucket', max_keys: 1000, prefix: '0/' }).and_return(listed)
      expect(client).to receive(:delete_objects).
        with({ bucket: 'my-image-bucket', delete: { objects: [{ key: '0/slide-1.webp' }], quiet: true } })
      expect(SlideHub::Cloud::Engine::Aws.delete_generated_files('0')).to eq(true)
    end

    it 'does not delete anything for a key with a slash' do
      expect(Aws::S3::Client).not_to receive(:new)
      expect(SlideHub::Cloud::Engine::Aws.delete_slide('foo/bar')).to eq(false)
      expect(SlideHub::Cloud::Engine::Aws.delete_generated_files('foo/bar')).to eq(false)
    end

    it 'succeeds to get slide download url' do
      expect(SlideHub::Cloud::Engine::Aws.get_slide_download_url('myblob')).to eq('https://signed.example.com')
    end

    it 'tells that a file is missing only when S3 says it is not found' do
      client = double('S3 client')
      allow(Aws::S3::Client).to receive(:new).and_return(client)
      allow(client).to receive(:head_object).with(bucket: 'bucket', key: 'gone').and_raise(Aws::S3::Errors::NotFound.new(nil, 'Not Found'))
      allow(client).to receive(:head_object).with(bucket: 'bucket', key: 'here').and_return(double('head'))
      allow(client).to receive(:head_object).with(bucket: 'bucket', key: 'unknown').and_raise(Seahorse::Client::NetworkingError.new(StandardError.new('timeout')))
      expect(SlideHub::Cloud::Engine::Aws.file_missing?('bucket', 'gone')).to eq(true)
      expect(SlideHub::Cloud::Engine::Aws.file_missing?('bucket', 'here')).to eq(false)
      expect(SlideHub::Cloud::Engine::Aws.file_missing?('bucket', 'unknown')).to eq(false)
    end

    it 'copies the original file to another key in the same bucket' do
      client = double('S3 client')
      allow(Aws::S3::Client).to receive(:new).and_return(client)
      bucket = SlideHub::Cloud::Engine::Aws.config.bucket_name
      expect(client).to receive(:copy_object).with(hash_including(bucket: bucket, copy_source: "#{bucket}/old", key: 'new'))
      expect(SlideHub::Cloud::Engine::Aws.copy_slide('old', 'new')).to eq(true)
    end
  end
end

describe 'SlideHub::Cloud::Engine::AWS without access_id and secret_key' do
  before do
    SlideHub::Cloud::Engine::Aws.configure do |config|
      config.region = 'ap-northeast-1'
      config.aws_access_id = nil
      config.aws_secret_key = nil
      config.bucket_name = 'my-bucket'
      config.image_bucket_name = 'my-image-bucket'
      config.sqs_url = 'https://www.ryuzee.com'
      config.use_s3_static_hosting = '0'
      config.cdn_base_url = ''
    end
  end

  describe 'create_policy_proc' do
    it 'returns policy' do
      # インスタンスロールなどから得た認証情報があることにする
      credentials = instance_double(Aws::Credentials, access_key_id: 'iam_access_key',
                                                      secret_access_key: 'iam_secret_access_key',
                                                      session_token: 'iam_session_token')
      client = double('S3 client', config: double(credentials: double(credentials: credentials)))
      allow(Aws::S3::Client).to receive(:new).and_return(client)
      base_time = Time.utc(2016, 1, 1, 23, 59, 59, 0)
      value = SlideHub::Cloud::Engine::Aws.create_policy_proc(base_time, 'a' * 32)
      expect(value['signature']).to eq('f20a70b947a43437fed058774a406c2de6acdf59cf897689b5cb81cfb320ec24')
      expect(value['date_ymd']).to eq('20160101')
      expect(value['date_gm']).to eq('20160101T235959Z')
      policy = JSON.parse(Base64.strict_decode64(value['base64_policy']))
      expect(policy['expiration']).to eq('2016-01-02T01:59:59Z')
      expected_conditions = [
        { 'bucket' => 'my-bucket' },
        { 'key' => 'a' * 32 },
        { 'acl' => 'public-read' },
        { 'success_action_status' => '201' },
        ['starts-with', '$Content-Type', 'application/octetstream'],
        { 'x-amz-meta-uuid' => '14365123651274' },
        ['starts-with', '$x-amz-meta-tag', ''],
        { 'x-amz-credential' => 'iam_access_key/20160101/ap-northeast-1/s3/aws4_request' },
        { 'x-amz-algorithm' => 'AWS4-HMAC-SHA256' },
        { 'x-amz-date' => '20160101T235959Z' },
        { 'x-amz-security-token' => 'iam_session_token' },
      ]
      expect(policy['conditions']).to eq(expected_conditions)
    end
  end
end
