/* $Id$ */

#include "config.h"

#include <string.h>
#include <wired/wired.h>

#include "configfile.h"


static wi_boolean_t					wd_configfile_line_has_name(wi_string_t *, wi_string_t *);
static wi_boolean_t					wd_configfile_line_is_example(wi_string_t *, wi_string_t *);


/* Returns the contents of a config file in which only the lines of this setting are different. The new line takes the place
   of the first one, or follows its example in a comment, like in WCConfig of Wired Classic Server.app. Without a value, there is
   none. */
wi_string_t * wd_configfile_by_setting(wi_string_t *contents, wi_string_t *name, wi_string_t *value) {
	wi_mutable_array_t	*new_lines;
	wi_array_t			*lines;
	wi_string_t			*line, *ending;
	wi_uinteger_t		i, count, index = WI_NOT_FOUND, example = WI_NOT_FOUND;
	
	new_lines	= wi_mutable_array();
	lines		= wi_string_components_separated_by_string(contents, WI_STR("\n"));
	count		= wi_array_count(lines);
	ending		= wi_string_has_suffix(WI_ARRAY(lines, 0), WI_STR("\r")) ? WI_STR("\r") : WI_STR("");
	
	for(i = 0; i < count; i++) {
		line = WI_ARRAY(lines, i);
		
		if(wd_configfile_line_has_name(line, name)) {
			if(index == WI_NOT_FOUND)
				index = wi_array_count(new_lines);
		} else {
			wi_mutable_array_add_data(new_lines, line);
			
			if(example == WI_NOT_FOUND && wd_configfile_line_is_example(line, name))
				example = wi_array_count(new_lines);
		}
	}
	
	if(value) {
		count = wi_array_count(new_lines);
		
		/* the last part is empty if the last line has an end */
		if(index == WI_NOT_FOUND)
			index = (example != WI_NOT_FOUND) ? example : (wi_string_length(WI_ARRAY(new_lines, count - 1)) == 0) ? count - 1 : count;
		
		line = wi_string_with_format(WI_STR("%@ = %@%@"), name, value, ending);
		
		if(index < count) {
			wi_mutable_array_insert_data_at_index(new_lines, line, index);
		} else {
			wi_mutable_array_add_data(new_lines, line);
			wi_mutable_array_add_data(new_lines, WI_STR(""));
		}
	}
	
	return wi_array_components_joined_by_string(new_lines, WI_STR("\n"));
}



/* As libwired reads it */
static wi_boolean_t wd_configfile_line_has_name(wi_string_t *line, wi_string_t *name) {
	wi_uinteger_t	index;
	
	line	= wi_string_by_deleting_surrounding_whitespace(line);
	index	= wi_string_index_of_string(line, WI_STR("="), 0);
	
	if(wi_string_has_prefix(line, WI_STR("#")) || index == WI_NOT_FOUND)
		return false;
	
	return (wi_string_case_insensitive_compare(wi_string_by_deleting_surrounding_whitespace(wi_string_substring_to_index(line, index)), name) == 0);
}



static wi_boolean_t wd_configfile_line_is_example(wi_string_t *line, wi_string_t *name) {
	return wi_string_has_prefix(line, wi_string_with_format(WI_STR("#%@ ="), name));
}
