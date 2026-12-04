# frozen_string_literal: true

require 'openssl'
require 'rbconfig'
require 'yaml'
require 'puppet/indirector/plain'

class Puppet::Node::Foreman < Puppet::Indirector::Plain
  def find(request)
    node = super
    node.environment = request.environment
    facts = request.options[:facts].is_a?(Puppet::Node::Facts) ? request.options[:facts] : nil

    node.fact_merge(facts)

    if node.facts && SETTINGS[:facts]
      begin
        certname = request.key
        req = generate_fact_request(certname, node)
        upload_facts(certname, req)
      rescue StandardError => e
        Puppet.err e
      end
    end

    node
  end

  private

  @@settings_file ||= if RbConfig::CONFIG['host_os'] =~ /freebsd|dragonfly/i
                        '/usr/local/etc/puppet/foreman.yaml'
                      elsif File.exist?('/etc/puppetlabs/puppet/foreman.yaml')
                        '/etc/puppetlabs/puppet/foreman.yaml'
                      else
                        '/etc/puppet/foreman.yaml'
                      end

  SETTINGS = File.exist?(@@settings_file) ? YAML.load_file(@@settings_file) : {}

  def url
    SETTINGS[:url] || raise(Puppet::Error, "Must provide URL in #{@@settings_file}")
  end

  def initialize_http(uri)
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = SETTINGS[:timeout]
    http.read_timeout = SETTINGS[:timeout]
    http.use_ssl = uri.scheme == 'https'
    if http.use_ssl?
      if SETTINGS[:ssl_ca] && !SETTINGS[:ssl_ca].empty?
        http.ca_file = SETTINGS[:ssl_ca]
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      else
        http.verify_mode = OpenSSL::SSL::VERIFY_NONE
      end
      if SETTINGS[:ssl_cert] && !SETTINGS[:ssl_cert].empty? && SETTINGS[:ssl_key] && !SETTINGS[:ssl_key].empty?
        http.cert = OpenSSL::X509::Certificate.new(File.read(SETTINGS[:ssl_cert]))
        http.key = OpenSSL::PKey::RSA.new(File.read(SETTINGS[:ssl_key]), nil)
      end
    end
    http
  end

  def build_body(certname, node)
    facts = node.facts.values.to_h.dup
    hostname = facts['fqdn'] || certname

    # if there is no environment in facts get it from node
    unless facts.key?('environment') || facts.key?('agent_specified_environment')
      facts['environment'] = node.environment_name.to_s
    end

    begin
      require 'facter'
      facts['puppetmaster_fqdn'] = Facter.value('networking.fqdn').to_s
    rescue LoadError
      facts['puppetmaster_fqdn'] = `hostname -f`.strip
    end

    if SETTINGS[:trusted_facts]
      trusted = Puppet.lookup(:trusted_information) { nil }
      facts['trusted'] = trusted.to_h if trusted
    end

    # filter any non-printable char from the value, if it is a String
    facts.each do |key, val|
      facts[key] = val.scan(/[[:print:]]/).join if val.is_a? String
    end

    { 'facts' => facts, 'name' => hostname, 'certname' => certname }
  end

  def generate_fact_request(certname, node)
    uri = URI.parse("#{url}/api/hosts/facts")
    req = Net::HTTP::Post.new(uri.request_uri)
    req.add_field('Accept', 'application/json,version=2')
    req.content_type = 'application/json'
    req.body = build_body(certname, node).to_json
    req
  rescue StandardError => e
    raise "Could not generate facts for Foreman: #{e}"
  end

  def upload_facts(certname, req)
    return nil if req.nil?

    uri = URI.parse("#{url}/api/hosts/facts")
    begin
      initialize_http(uri).start do |http|
        response = http.request(req)
        unless response.code.start_with?('2')
          raise "#{certname}: During the fact upload the server responded with: #{response.code} #{response.message}.\n#{response.body}"
        end
      end
    rescue StandardError => e
      raise "Could not upload facts to Foreman: #{e}"
    end
  end
end
