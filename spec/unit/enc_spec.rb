require 'spec_helper'
require 'yaml'
require 'tempfile'

class Enc
  $puppetssldir = Dir.mktmpdir 'puppetsigneddir'

  settings = Tempfile.new('foreman.yaml')
  settings.write(<<-EOF)
---
:url: "http://localhost:3000"
:facts: true
:trusted_facts: true
:puppetsigneddir: "#{$puppetssldir}"
:puppetdir: "/var/lib/puppet"
  EOF
  settings.close
  $settings_file = settings.path

  custom_trusted_oid_mapping = Tempfile.new('custom_trusted_oid_mapping.yaml')
  custom_trusted_oid_mapping.write(<<-EOF)
---
oid_mapping:
  1.3.6.1.4.1.34380.1.2.1.1:
    shortname: 'foreman_ext'
    longname: 'Custom Foreman External Node OID'
  EOF
  custom_trusted_oid_mapping.close
  $custom_trusted_oid_mapping_file = custom_trusted_oid_mapping.path

  eval File.read(File.join(__dir__, '..', '..', 'files', 'enc.rb'))
end

describe 'foreman_external_node' do
  # Get our ruby
  let(:enc) { Enc.new }

  it "should connect to the URL in the manifest" do
    webstub = stub_request(:post, "http://localhost:3000/api/hosts/facts").with(:body => {"fake"=>"data"})

    expect(enc).to receive(:stat_file).with('fake.host.fqdn.com-push-facts').exactly(5).times.and_return("/tmp/fake.host.fqdn.com-push-facts.yaml")
    # first :exists? call is for 'push-facts'; second one for fixture facts
    allow(File).to receive(:exists?).and_return(false, true)
    allow(File).to receive(:stat).and_return(double(:mtime => Time.now.utc))
    expect(enc).to receive(:build_body).and_return({'fake' => 'data'})

    req = enc.generate_fact_request('fake.host.fqdn.com',"#{static_fixture_path}/fake.host.fqdn.com.yaml")
    enc.upload_facts('fake.host.fqdn.com',req)
    expect(webstub).to have_been_requested

    # test pushing facts async
    http_fact_requests = []
    http_fact_requests << ['fake.host.fqdn.com', req]
    enc.upload_facts_parallel(http_fact_requests)

    expect(webstub).to have_been_requested.times(2)

    http_fact_requests << ['fake.host.fqdn.com', req]
    http_fact_requests << ['fake.host.fqdn.com', req]
    enc.upload_facts_parallel(http_fact_requests)

    expect(webstub).to have_been_requested.times(4)
  end

  it "should not generate fact request when facts file is missing" do
    expect(enc).to receive(:stat_file).with('fake.host.fqdn.com-push-facts').and_return("/tmp/fake.host.fqdn.com-push-facts.yaml")
    # first :exists? call is for 'push-facts'; second one for non-existent facts
    allow(File).to receive(:exists?).and_return(false)
    allow(File).to receive(:stat).and_return(double(:mtime => Time.now.utc))

    req = enc.generate_fact_request('fake.host.fqdn.com','non-existent-facts.yaml')
    expect(req).to be_nil
  end

  it "should have the correct certname and hostname" do
    # create ca cert
    ca_key = OpenSSL::PKey::RSA.new 4096
    ca_cert = OpenSSL::X509::Certificate.new
    ca_cert.version = 2
    ca_cert.serial = 0
    ca_cert.not_before = Time.now
    ca_cert.not_after = Time.now + 15 * 365 * 24 * 60 * 60
    ca_cert.public_key = ca_key.public_key
    ca_cert.subject = OpenSSL::X509::Name.parse 'CN=Puppet CA: puppet.example.com'
    ca_cert.issuer = ca_cert.subject

    ca_factory = OpenSSL::X509::ExtensionFactory.new
    ca_factory.issuer_certificate = ca_cert
    ca_factory.subject_certificate = ca_cert

    ca_cert.add_extension(ca_factory.create_extension('basicConstraints', 'CA:TRUE', true))
    ca_cert.add_extension(ca_factory.create_extension('keyUsage', 'keyCertSign,cRLSign', true))
    ca_cert.add_extension(ca_factory.create_extension('subjectKeyIdentifier', 'hash', false))
    ca_cert.add_extension(ca_factory.create_extension('nsComment', 'Puppet Server Internal Certificate', false))
    ca_cert.add_extension(ca_factory.create_extension('authorityKeyIdentifier', 'keyid:always', false))
    ca_cert.sign(ca_key, OpenSSL::Digest.new('SHA256'))

    # create client cert with custom OIDs
    key = OpenSSL::PKey::RSA.new 4096
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.not_before = Time.now
    cert.not_after = Time.now + 15 * 365 * 24 * 60 * 60
    cert.public_key = key.public_key
    cert.subject = OpenSSL::X509::Name.parse 'CN=fake2.host.fqdn.com'
    cert.issuer = ca_cert.subject

    factory = OpenSSL::X509::ExtensionFactory.new
    factory.issuer_certificate = ca_cert
    factory.subject_certificate = cert

    cert.add_extension(factory.create_extension('basicConstraints', 'CA:FALSE', true))
    cert.add_extension(factory.create_extension('keyUsage', 'digitalSignature,keyEncipherment', true))
    cert.add_extension(factory.create_extension('extendedKeyUsage', 'serverAuth,clientAuth', true))
    cert.add_extension(factory.create_extension('subjectKeyIdentifier', 'hash', false))
    cert.add_extension(factory.create_extension('nsComment', 'Puppet Server Internal Certificate', false))
    cert.add_extension(factory.create_extension('authorityKeyIdentifier', 'keyid:always', false))
    cert.add_extension(factory.create_extension('subjectAltName', 'DNS:fake2,DNS:fake2.host', false))
    cert.add_extension(OpenSSL::X509::Extension.new('challengePassword', OpenSSL::ASN1::UTF8String.new('mySuperAwesomePassword').to_der))
    cert.add_extension(OpenSSL::X509::Extension.new('pp_project', OpenSSL::ASN1::UTF8String.new('theforeman')))
    cert.add_extension(OpenSSL::X509::Extension.new('pp_product', OpenSSL::ASN1::PrintableString.new('foreman').to_der))
    cert.add_extension(OpenSSL::X509::Extension.new('1.3.6.1.4.1.34380.1.2.1.1', OpenSSL::ASN1::UTF8String.new('foreman_extension')))
    cert.add_extension(OpenSSL::X509::Extension.new('1.3.6.1.4.1.34380.1.2.1.2', OpenSSL::ASN1::UTF8String.new('foreman_unmapped').to_der))

    cert.sign(ca_key, OpenSSL::Digest.new('SHA256'))

    subject_key_identifier = cert.subject_key_identifier.unpack1('H*').scan(/../).join(':').upcase
    authority_key_identifier = cert.authority_key_identifier.unpack1('H*').scan(/../).join(':').upcase

    File.open("#{$puppetssldir}/fake2.host.fqdn.com.pem", 'w') do |f|
      f.write cert.to_pem
    end

    # fake2 does not appear in the fixture, so we know it
    # must be preferring the passed-in certname from ARGV
    hash = enc.build_body('fake2.host.fqdn.com', "#{static_fixture_path}/fake.host.fqdn.com.yaml")
    expect(hash['certname']).to eql 'fake2.host.fqdn.com'
    expect(hash['name']).to eql 'fake.host.fqdn.com'
    expect(hash['facts']).to be_a(Hash)
    expect(hash['facts']['trusted']['basicConstraints']).to eql 'CA:FALSE'
    expect(hash['facts']['trusted']['nsComment']).to eql 'Puppet Server Internal Certificate'
    expect(hash['facts']['trusted']['authorityKeyIdentifier']).to eql authority_key_identifier
    expect(hash['facts']['trusted']['subjectKeyIdentifier']).to eql subject_key_identifier
    expect(hash['facts']['trusted']['subjectAltName']).to eql 'fake2, fake2.host'
    expect(hash['facts']['trusted']['keyUsage']).to eql 'Digital Signature, Key Encipherment'
    expect(hash['facts']['trusted']['extendedKeyUsage']).to eql 'serverAuth, clientAuth'
    expect(hash['facts']['trusted']['challengePassword']).to eql 'mySuperAwesomePassword'
    expect(hash['facts']['trusted']['pp_project']).to eql 'theforeman'
    expect(hash['facts']['trusted']['pp_product']).to eql 'foreman'
    expect(hash['facts']['trusted']['foreman_ext']).to eql 'foreman_extension'
    expect(hash['facts']['trusted']['1.3.6.1.4.1.34380.1.2.1.2']).to eql 'foreman_unmapped'
  end
end
