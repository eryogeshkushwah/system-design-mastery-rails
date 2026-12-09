# frozen_string_literal: true

# Specs for authorization.rb.

require_relative "../authorization"

RSpec.describe Authorization do
  ALICE = Authorization::User.new("alice", "acme")
  BOB = Authorization::User.new("bob", "acme")
  ADMIN = Authorization::User.new("root", "acme", is_admin: true)
  EVE = Authorization::User.new("eve", "globex")
  EVE_ADMIN = Authorization::User.new("boss", "globex", is_admin: true)

  def api_with_doc(**options)
    api = Authorization::DocumentAPI.new(SequentialCodes.new, **options)
    [api, api.create(ALICE, "alice's plan")]
  end

  describe "policy" do
    it "allows owners to do everything" do
      api, doc_id = api_with_doc
      expect(api.read(ALICE, doc_id)).to eq("alice's plan")
      api.edit(ALICE, doc_id, "v2")
      api.share(ALICE, doc_id, BOB)
      api.delete(ALICE, doc_id)
      expect(api.length).to eq(0)
    end

    it "allows a shared reader to read, but not edit, delete, or reshare" do
      api, doc_id = api_with_doc
      api.share(ALICE, doc_id, BOB)
      expect(api.read(BOB, doc_id)).to eq("alice's plan")
      expect { api.edit(BOB, doc_id, "hacked") }.to raise_error(Authorization::Forbidden)
      expect { api.delete(BOB, doc_id) }.to raise_error(Authorization::Forbidden)
      expect { api.share(BOB, doc_id, ADMIN) }.to raise_error(Authorization::Forbidden)
    end

    it "allows an admin to read and delete in their org, but not edit" do
      api, doc_id = api_with_doc
      expect(api.read(ADMIN, doc_id)).to eq("alice's plan")
      expect { api.edit(ADMIN, doc_id, "changed") }.to raise_error(Authorization::Forbidden)
      api.delete(ADMIN, doc_id)
      expect(api.length).to eq(0)
    end

    it "prevents anyone from crossing orgs, not even an admin" do
      api, doc_id = api_with_doc
      [EVE, EVE_ADMIN].each do |outsider|
        expect { api.read(outsider, doc_id) }.to raise_error(Authorization::NotFound)
        expect { api.delete(outsider, doc_id) }.to raise_error(Authorization::NotFound)
        expect { api.edit(outsider, doc_id, "x") }.to raise_error(Authorization::NotFound)
      end
    end

    it "prevents an owner from sharing outside their org" do
      api, doc_id = api_with_doc
      expect { api.share(ALICE, doc_id, EVE) }.to raise_error(ArgumentError)
      expect { api.read(EVE, doc_id) }.to raise_error(Authorization::NotFound)
    end

    it "treats an unknown action as an error, not a quiet yes or no" do
      api, doc_id = api_with_doc
      expect { described_class.allowed?(ALICE, "admin", api.docs[doc_id]) }.to raise_error(ArgumentError)
    end
  end

  describe "hiding existence" do
    it "makes a forbidden document look identical to a missing one" do
      api, doc_id = api_with_doc
      forbidden_msg = nil
      missing_msg = nil

      expect do
        api.read(EVE, doc_id)
      rescue Authorization::NotFound => e
        forbidden_msg = e.message
        raise
      end.to raise_error(Authorization::NotFound)

      expect do
        api.read(EVE, "zzzz")
      rescue Authorization::NotFound => e
        missing_msg = e.message
        raise
      end.to raise_error(Authorization::NotFound)

      expect(forbidden_msg.sub(doc_id, "?")).to eq(missing_msg.sub("zzzz", "?"))
    end

    it "raises Forbidden when hiding is off" do
      api, doc_id = api_with_doc(hide_existence: false)
      expect { api.read(EVE, doc_id) }.to raise_error(Authorization::Forbidden)
      expect { api.read(EVE, "zzzz") }.to raise_error(Authorization::NotFound)
    end

    it "gives a reader 403 on edit while a stranger still gets 404" do
      api, doc_id = api_with_doc(hide_existence: true)
      api.share(ALICE, doc_id, BOB)
      expect { api.edit(BOB, doc_id, "new") }.to raise_error(Authorization::Forbidden)
      expect { api.edit(EVE, doc_id, "new") }.to raise_error(Authorization::NotFound)
    end
  end

  describe "broken API (check: false)" do
    it "lets any logged-in user read and edit anything when checks are off" do
      # The IDOR bug itself, pinned down so the chapter's "before" is real.
      api, doc_id = api_with_doc(check: false)
      expect(api.read(EVE, doc_id)).to eq("alice's plan")
      api.edit(EVE, doc_id, "owned")
      api.share(EVE, doc_id, EVE_ADMIN)
      expect(api.list_readable(EVE)).to include(doc_id)
    end

    it "shows random IDs do not stop a reader who knows the ID" do
      api = Authorization::DocumentAPI.new(RandomCodes.new(7, Random.new(3)), check: false)
      doc_id = api.create(ALICE, "secret")
      expect(api.read(EVE, doc_id)).to eq("secret")
    end
  end

  describe "every request matches the policy" do
    it "ensures no endpoint grants anything the policy does not" do
      # The property the chapter teaches: no endpoint grants anything the policy doesn't.
      users = [ALICE, BOB, ADMIN, EVE, EVE_ADMIN]
      rng = Random.new(5)

      users.product(users).each do |owner, reader|
        share_reader = reader.org == owner.org && reader != owner && rng.rand < 0.5

        users.product(Authorization::ACTIONS).each do |user, action|
          # A fresh document prevents deletion from affecting later tests.
          api = Authorization::DocumentAPI.new(SequentialCodes.new)
          doc_id = api.create(owner, "doc")
          api.share(owner, doc_id, reader) if share_reader

          doc = api.docs[doc_id]
          expected = described_class.allowed?(user, action, doc)
          endpoint = {
            "read" => -> { api.read(user, doc_id) },
            "edit" => -> { api.edit(user, doc_id, "doc") },
            "share" => -> { api.share(user, doc_id, owner) },
            "delete" => -> { api.delete(user, doc_id) }
          }.fetch(action)

          if expected
            endpoint.call
            expect(api.length).to eq(0) if action == "delete"
          else
            expected_error = if described_class.allowed?(user, "read", doc)
                               Authorization::Forbidden
                             else
                               Authorization::NotFound
                             end
            expect { endpoint.call }.to raise_error(expected_error)
            expect(api.length).to eq(1) if action == "delete"
          end
        end
      end
    end

    it "filters list_readable by the same policy" do
      api = Authorization::DocumentAPI.new(SequentialCodes.new)
      mine = api.create(ALICE, "a")
      shared = api.create(BOB, "b")
      api.create(BOB, "not shared")
      api.create(EVE, "other company")
      api.share(BOB, shared, ALICE)

      expect(api.list_readable(ALICE).sort).to eq([mine, shared].sort)
      expect(api.list_readable(ADMIN).length).to eq(3) # all of acme, none of globex
    end

    it "makes a deleted document gone for its owner too" do
      api, doc_id = api_with_doc
      api.delete(ALICE, doc_id)
      expect { api.read(ALICE, doc_id) }.to raise_error(Authorization::NotFound)
    end

    it "lists nothing for an empty store" do
      expect(Authorization::DocumentAPI.new(SequentialCodes.new).list_readable(ALICE)).to eq([])
    end
  end
end
