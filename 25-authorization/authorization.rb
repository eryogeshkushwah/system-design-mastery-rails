# frozen_string_literal: true

# Authorization: checking "may THIS user do THIS action to THIS object?" on every request.
#
# *Authentication* answers "who are you?" (a login). *Authorization* answers "are you allowed?".
# An API that checks only the first lets any logged-in user read anyone's data by changing an ID
# in the URL. That bug is called **IDOR** (insecure direct object reference); OWASP calls it
# **BOLA** (broken object level authorization) and ranks it the top API security risk of 2023.
#
# Reading order:
#   1. Authorization::User / Document - who is asking, and what they're asking about.
#   2. Authorization.allowed?         - the whole policy, in one function. Deny by default.
#   3. Authorization::DocumentAPI     - every endpoint loads documents through one checked method.
#
# Terms used below:
#   deny by default - nothing is allowed unless a rule says so; a missing rule means "no".
#   tenant          - one customer organisation sharing the system with others. Here, an org.
#   403 / 404       - HTTP "forbidden" / "not found". Answering 404 for both hides which IDs exist.

require "set"
# Document IDs come from chapter 05's code generators, required rather than copied.
require_relative "../05-url-shortener/url_shortener"

module Authorization
  ACTIONS = %w[read edit delete share].freeze

  # A logged-in user belonging to one tenant org.
  class User
    attr_reader :id, :org, :is_admin

    def initialize(id, org, is_admin: false)
      @id = id
      @org = org
      @is_admin = is_admin # an admin of their own org, never of anyone else's
    end

    def admin?
      @is_admin
    end

    def ==(other)
      other.is_a?(User) && @id == other.id && @org == other.org && @is_admin == other.is_admin
    end
    alias eql? ==

    def hash
      [@id, @org, @is_admin].hash
    end
  end

  # A stored document owned by one user within an org.
  class Document
    attr_accessor :id, :org, :owner, :title, :readers

    def initialize(id:, org:, owner:, title:, readers: Set.new)
      @id = id
      @org = org
      @owner = owner
      @title = title
      @readers = readers # users the owner shared it with
    end
  end

  module_function

  # The policy. Every true below is one rule; falling off the end means "no".
  def allowed?(user, action, doc)
    unless ACTIONS.include?(action)
      # An unknown action is a bug in the caller. Raise, so it can't quietly become a yes.
      raise ArgumentError, "unknown action #{action.inspect}; expected one of #{ACTIONS.inspect}"
    end
    return false if user.org != doc.org # tenant isolation comes first: no rule below may cross orgs
    return true if user.id == doc.owner # owners may do everything to their own documents
    return true if action == "read" && doc.readers.include?(user.id)
    return true if %w[read delete].include?(action) && user.admin? # admins read/delete in org, not edit

    false # deny by default
  end

  # HTTP 404. Used for a missing document AND, by default, for one you may not touch.
  class NotFound < KeyError; end

  # HTTP 403. Only raised when the API is told it may reveal that a document exists.
  class Forbidden < StandardError; end

  # An in-memory document service. `check: false` is the bug: it trusts any logged-in user.
  class DocumentAPI
    attr_accessor :check, :hide_existence
    attr_reader :docs

    def initialize(ids, check: true, hide_existence: true)
      @ids = ids
      @check = check
      @hide_existence = hide_existence
      @docs = {} # stands in for the database: id -> Document
    end

    def create(user, title)
      doc_id = @ids.next_code(@docs) # it only needs the taken IDs
      @docs[doc_id] = Document.new(id: doc_id, org: user.org, owner: user.id, title: title)
      doc_id
    end

    def read(user, doc_id)
      load_doc(user, "read", doc_id).title
    end

    def edit(user, doc_id, title)
      load_doc(user, "edit", doc_id).title = title
    end

    def delete(user, doc_id)
      load_doc(user, "delete", doc_id)
      @docs.delete(doc_id)
    end

    def share(user, doc_id, reader)
      doc = load_doc(user, "share", doc_id)
      if @check && reader.org != doc.org
        # Checking the actor isn't enough: the TARGET of a share must be checked too, or
        # an owner could hand their company's document to someone outside it.
        raise ArgumentError, "can't share #{doc_id.inspect} outside org #{doc.org.inspect}"
      end
      doc.readers.add(reader.id)
    end

    # IDs the user may read. Filter by the SAME policy: a list endpoint is an endpoint.
    def list_readable(user)
      # SIMPLIFICATION: scans every document. A real database filters in the query
      # (WHERE org = ? AND (owner = ? OR ...)), which must encode the same rules.
      @docs.each_with_object([]) do |(doc_id, doc), readable|
        readable << doc_id if !@check || Authorization.allowed?(user, "read", doc)
      end
    end

    def length
      @docs.size
    end
    alias size length

    private

    # The ONE way endpoints reach a document. Putting the check here, instead of in each
    # endpoint, means a new endpoint can't forget it: it would have to bypass load_doc.
    def load_doc(user, action, doc_id)
      doc = @docs[doc_id]
      raise NotFound, "no document #{doc_id.inspect}" if doc.nil?

      if @check && !Authorization.allowed?(user, action, doc)
        if @hide_existence && !Authorization.allowed?(user, "read", doc)
          # Same exception and same message as a missing ID, so a scan learns nothing.
          raise NotFound, "no document #{doc_id.inspect}"
        end

        raise Forbidden, "#{user.id} may not #{action} #{doc_id.inspect}"
      end

      doc
    end
  end
end
