# frozen_string_literal: true

require 'spec_helper'

require_relative '../../files/node_terminus'

describe Puppet::Node::Foreman do
  let(:nodename) { 'mynode' }
  let(:puppetmaster_fqdn) { 'puppetmaster.example.com' }
  let(:indirection_fact_values) { { :afact => 'a value', 'puppetmaster_fqdn' => puppetmaster_fqdn } }
  let(:indirection_facts) { Puppet::Node::Facts.new(nodename, indirection_fact_values) }
  let(:request_fact_values) { { foo: 'bar' } }
  let(:request_facts) { Puppet::Node::Facts.new(nodename, request_fact_values) }
  let(:environment) { Puppet::Node::Environment.create(:myenv, []) }
  let(:request) { Puppet::Indirector::Request.new(:node, :find, nodename, nil, environment: environment) }
  let(:node_indirection) { described_class.new }

  before do
    allow(Facter).to receive(:value).with('networking.fqdn').and_return(puppetmaster_fqdn)
    stub_const('Puppet::Node::Foreman::SETTINGS',
               {
                 url: 'https://foreman.example.com',
                 facts: false,
                 trusted_facts: false
               })
  end

  it 'merges facts from the request if supplied' do
    expect(Puppet::Node::Facts.indirection).not_to receive(:find)
    request.options[:facts] = request_facts
    node = node_indirection.find(request)
    expect(node.parameters).to include(request_fact_values)
    expect(node.facts).to eq(request_facts)
  end

  it 'finds facts if none are supplied' do
    expect(Puppet::Node::Facts.indirection).to receive(:find)
      .with(nodename, { environment: environment })
      .and_return(indirection_facts)

    request.options.delete(:facts)

    node = node_indirection.find(request)

    expect(node.parameters).to include(indirection_fact_values)
    expect(node.facts).to eq(indirection_facts)
  end

  it 'sets the node environment from the request' do
    expect(node_indirection.find(request).environment).to eq(environment)
  end

  it 'reports to Foreman if :facts => "true"' do
    stub_const('Puppet::Node::Foreman::SETTINGS',
               {
                 url: 'https://foreman.example.com',
                 facts: true,
                 trusted_facts: false
               })

    body = {
      'facts' => indirection_fact_values.merge('environment' => environment), 'name' => nodename,
      'certname' => nodename
    }.to_json

    webstub = stub_request(:post, 'https://foreman.example.com/api/hosts/facts')
              .with(
                body: body,
                headers: {
                  'Accept' => ['*/*', 'application/json,version=2'],
                  'Content-Type' => 'application/json'
                }
              ).to_return(status: 200)

    expect(Puppet::Node::Facts.indirection).to receive(:find)
      .with(nodename, { environment: environment })
      .and_return(indirection_facts)

    node = node_indirection.find(request)

    expect(node.parameters).to include(indirection_fact_values)
    expect(node.facts).to eq(indirection_facts)
    expect(webstub).to have_been_requested.times(1)
  end

  it 'reports trusted facts to Foreman if :trusted_facts => "true"' do
    stub_const('Puppet::Node::Foreman::SETTINGS',
               {
                 url: 'https://foreman.example.com',
                 facts: true,
                 trusted_facts: true
               })

    trusted_facts = {
      'trusted' => {
        'authenticated' => 'local',
        'certname' => 'testing',
        'extensions' => {},
        'hostname' => 'testing',
        'domain' => nil,
        'external' => { 'trusted_testhelper' => true }
      }
    }

    body = {
      'facts' => indirection_fact_values.merge('environment' => environment).merge(trusted_facts),
      'name' => nodename,
      'certname' => nodename
    }.to_json

    webstub = stub_request(:post, 'https://foreman.example.com/api/hosts/facts')
              .with(
                body: body,
                headers: {
                  'Accept' => ['*/*', 'application/json,version=2'],
                  'Content-Type' => 'application/json'
                }
              ).to_return(status: 200)

    expect(Puppet::Node::Facts.indirection).to receive(:find)
      .with(nodename, { environment: environment })
      .and_return(indirection_facts)

    node = node_indirection.find(request)

    expect(node.parameters).to include(indirection_fact_values)
    expect(node.facts).to eq(indirection_facts)
    expect(webstub).to have_been_requested.times(1)
  end
end
