module Admin
  module DeletionRestrictionsHelper
    def deletion_restrictions(record)
      record.class.reflect_on_all_associations(:has_many).filter_map do |association|
        next unless association.options[:dependent] == :restrict_with_error
        next unless record.public_send(association.name).exists?

        record.class.human_attribute_name(association.name)
      end
    end
  end
end
