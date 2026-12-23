require 'rails_helper'
require 'digest/md5'
require 'tempfile'
require 'securerandom'
require 'tmpdir'
require 'uri'

module Azure
  module Storage
    module Queue
      class DummyQueueService
        def self.create
          self.new
        end

        def create_message(queue_name, message)
          nil
        end

        def list_messages(queue_name, timeout, options = {})
          message = Entity::Queue::DummyMessage.new
          [message]
        end

        def create_queue(queue_name)
          nil
        end

        def delete_message(queue_name, message_object_id, message_object_pop_receipt)
          nil
        end
      end
    end

    module Entity
      module Queue
        class DummyMessage
          attr_accessor :id, :message_text, :pop_receipt

          def initialize
            @id = 1
            @pop_receipt = ''
            @message_text = ''
          end
        end
      end
    end

    module Blob
      class DummyBlobObject
        def name
          'dummy'
        end
      end

      class DummyBlobService
        def self.create
          self.new
        end

        def create_block_blob(container, key, content, options = {})
          nil
        end

        def list_blobs(container, options = {})
          result = []
          result.push(Azure::Storage::Blob::DummyBlobObject.new)
          result
        end

        def get_blob(container, key)
          return nil, 'hoge'
        end

        def delete_blob(container, key)
          nil
        end

        def generate_uri(uri, options = {})
          URI('http://www.example.com')
        end
      end
    end

    module Common
      module Core
        module Auth
          class DummySharedAccessSignature
            def signed_uri(uri, flag, service)
              'https://signed.example.com'
            end
          end
        end
      end
    end
  end
end

describe 'SlideHub::Cloud::Engine::Azure' do
  before do
    SlideHub::Cloud::Engine::Azure.configure do |config|
      config.bucket_name = 'my-bucket'
      config.image_bucket_name = 'my-image-bucket'
      config.cdn_base_url = ''
      config.queue_name = 'my-queue'
      config.azure_storage_access_key = 'azure_storage_access_key'
      config.azure_storage_account_name = 'azure_storage_account_name'
    end
  end

  describe 'resource_endpoint' do
    it 'return URL that includes image bucket name' do
      expect(SlideHub::Cloud::Engine::Azure.resource_endpoint).to eq('https://azure_storage_account_name.blob.core.windows.net/my-image-bucket')
    end
    it 'return CDN URL' do
      SlideHub::Cloud::Engine::Azure.configure do |config|
        config.cdn_base_url = 'https://sushi.example.com'
      end
      expect(SlideHub::Cloud::Engine::Azure.resource_endpoint).to eq('https://sushi.example.com/my-image-bucket')
    end
  end

  describe 'upload_endpoint' do
    it 'return URL that includes bucket name' do
      expect(SlideHub::Cloud::Engine::Azure.upload_endpoint).to eq('https://azure_storage_account_name.blob.core.windows.net/my-bucket')
    end
  end

  describe 'queue_endpoint' do
    it 'return URL that specifies queue endpoint' do
      expect(SlideHub::Cloud::Engine::Azure.queue_endpoint).to eq('https://azure_storage_account_name.queue.core.windows.net/')
    end
  end

  describe 'Blob Queue' do
    before do
      allow(Azure::Storage::Queue::QueueService).to receive(:new).and_return(Azure::Storage::Queue::DummyQueueService.new)
      allow(Azure::Storage::Queue::QueueService).to receive(:create).and_return(Azure::Storage::Queue::DummyQueueService.create)
    end

    it 'succeeds to send message' do
      expect(SlideHub::Cloud::Engine::Azure.send_message('hoge')).to eq(nil)
    end

    it 'succeeds to receive message' do
      expect(SlideHub::Cloud::Engine::Azure.receive_message(10).class.name).to eq('SlideHub::Cloud::Queue::Response')
      expect(SlideHub::Cloud::Engine::Azure.receive_message(10).exist?).to eq(true)
    end

    it 'succeeds to delete message' do
      msg = SlideHub::Cloud::Queue::Message.new(1, 'text', 'handle')
      expect(SlideHub::Cloud::Engine::Azure.delete_message(msg).class.name).to eq('NilClass')
    end

    it 'succeeds to delete messages all at once' do
      msg = []
      msg.push SlideHub::Cloud::Queue::Message.new(1, 'text', 'handle')
      expect(SlideHub::Cloud::Engine::Azure.batch_delete(msg).class.name).to eq('NilClass')
    end
  end

  describe 'copy_slide' do
    let(:blob_service) { double('BlobService') }
    let(:container) { SlideHub::Cloud::Engine::Azure.config.bucket_name }

    before do
      allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(blob_service)
    end

    it 'returns when the copy finishes right away' do
      expect(blob_service).to receive(:copy_blob).with(container, 'new', container, 'old').and_return(%w[id success])
      expect(SlideHub::Cloud::Engine::Azure.copy_slide('old', 'new')).to eq(true)
    end

    it 'waits until a pending copy finishes' do
      allow(blob_service).to receive(:copy_blob).and_return(%w[id pending])
      properties = double(properties: { copy_status: 'success' })
      expect(blob_service).to receive(:get_blob_properties).with(container, 'new').and_return(properties)
      allow(SlideHub::Cloud::Engine::Azure).to receive(:sleep)
      expect(SlideHub::Cloud::Engine::Azure.copy_slide('old', 'new')).to eq(true)
    end

    it 'raises when the copy fails' do
      allow(blob_service).to receive(:copy_blob).and_return(%w[id failed])
      expect { SlideHub::Cloud::Engine::Azure.copy_slide('old', 'new') }.to raise_error(RuntimeError, /failed/)
    end
  end

  describe 'Blob Storage' do
    before do
      allow(Azure::Storage::Blob::BlobService).to receive(:new).and_return(Azure::Storage::Blob::DummyBlobService.new)
      allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(Azure::Storage::Blob::DummyBlobService.create)
      allow(Azure::Storage::Common::Core::Auth::SharedAccessSignature).to receive(:new).and_return(Azure::Storage::Common::Core::Auth::DummySharedAccessSignature.new)
    end

    it 'succeeds to upload files' do
      files = []
      Tempfile.create('foo') do |f|
        files.push(f.path)
        expect(SlideHub::Cloud::Engine::Azure.upload_files('container', files, 'test').class.name).to eq('Array')
      end
    end

    it 'succeeds to get file list' do
      expect(SlideHub::Cloud::Engine::Azure.get_file_list('container', 'prefix').class.name).to eq('Array')
    end

    it 'succeeds to save file' do
      Dir.mktmpdir do |dir|
        destination = "#{dir}/#{SecureRandom.hex}"
        expect(SlideHub::Cloud::Engine::Azure.save_file('container', 'key', destination)).to eq(true)
        expect(File.exist?(destination)).to eq(true)
        expect(SlideHub::Cloud::Engine::Azure.save_file('container', 'key', nil)).to eq(false)
      end
    end

    it 'succeeds to delete files and sildes' do
      expect(SlideHub::Cloud::Engine::Azure.delete_slide('')).to eq(false)
      expect(SlideHub::Cloud::Engine::Azure.delete_slide('hoge')).to eq(true)
      expect(SlideHub::Cloud::Engine::Azure.delete_generated_files('')).to eq(false)
      expect(SlideHub::Cloud::Engine::Azure.delete_generated_files('hoge')).to eq(true)
    end

    it 'deletes only the files of the given key, not those of keys that start with the same letters' do
      service = double('Blob service')
      allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(service)
      expect(service).to receive(:delete_blob).with('my-bucket', '0')
      expect(SlideHub::Cloud::Engine::Azure.delete_slide('0')).to eq(true)

      expect(service).to receive(:list_blobs).with('my-image-bucket', { prefix: '0/', max_results: 1000 }).
        and_return([double(name: '0/slide-1.webp')])
      expect(service).to receive(:delete_blob).with('my-image-bucket', '0/slide-1.webp')
      expect(SlideHub::Cloud::Engine::Azure.delete_generated_files('0')).to eq(true)
    end

    it 'does not delete anything for a key with a slash' do
      expect(Azure::Storage::Blob::BlobService).not_to receive(:create)
      expect(SlideHub::Cloud::Engine::Azure.delete_slide('foo/bar')).to eq(false)
      expect(SlideHub::Cloud::Engine::Azure.delete_generated_files('foo/bar')).to eq(false)
    end

    it 'treats an original file that is already gone as deleted, but reports other errors' do
      service = double('Blob service')
      allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(service)
      error = lambda do |status|
        Azure::Core::Http::HTTPError.allocate.tap { |e| e.instance_variable_set(:@status_code, status) }
      end
      allow(service).to receive(:delete_blob).with('my-bucket', 'gone').and_raise(error.call(404))
      allow(service).to receive(:delete_blob).with('my-bucket', 'busy').and_raise(error.call(503))
      expect(SlideHub::Cloud::Engine::Azure.delete_slide('gone')).to eq(true)
      expect { SlideHub::Cloud::Engine::Azure.delete_slide('busy') }.to raise_error(Azure::Core::Http::HTTPError)
    end

    it 'tells that a file is missing only when Blob Storage answers 404' do
      service = double('Blob service')
      allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(service)
      error = lambda do |status|
        Azure::Core::Http::HTTPError.allocate.tap { |e| e.instance_variable_set(:@status_code, status) }
      end
      allow(service).to receive(:get_blob_properties).with('container', 'gone').and_raise(error.call(404))
      allow(service).to receive(:get_blob_properties).with('container', 'here').and_return(double('blob'))
      allow(service).to receive(:get_blob_properties).with('container', 'busy').and_raise(error.call(503))
      expect(SlideHub::Cloud::Engine::Azure.file_missing?('container', 'gone')).to eq(true)
      expect(SlideHub::Cloud::Engine::Azure.file_missing?('container', 'here')).to eq(false)
      expect(SlideHub::Cloud::Engine::Azure.file_missing?('container', 'busy')).to eq(false)
    end

    it 'succeeds to generate SAS url' do
      expect(SlideHub::Cloud::Engine::Azure.generate_sas_url('myblob')).to eq('https://signed.example.com')
    end

    it 'succeeds to get slide download url' do
      expect(SlideHub::Cloud::Engine::Azure.get_slide_download_url('myblob')).to eq('https://signed.example.com')
    end
  end
end
