#!/usr/bin/env bash
#
# Serialize bash variables to JSON output
#
# # Created
# Author: Dave Eddy <ysap@daveeddy.com>
# Date: July 09, 2026
# License: MIT
#
# # Contributors
# - Dave Eddy <ysap@daveeddy.com>

_jv-usage() {
	local usage
	IFS=$' \n\t' read -r -d '' usage <<-EOF
	Usage: jsonvar [-aev] [[name], ...]

	Serialize bash variables to JSON output

	Options
	    -a    show all variables
	    -e    show only exported variables
	    -v    show only the values of the variables
	    -h    show this message and exit
	EOF
	printf '%s\n' "$usage"
}

# validate strings that bash supports (no nul support)
# RFC 3629 section 4 ABNF as an ERE, matched as bytes (LC_ALL=C)
_jv-validate-utf8() {
	local LC_ALL=C
	local BASH_REMATCH
	local re=$'^('
	re+=$'[\x01-\x7f]'			# UTF8-1, no nul in bash
	re+=$'|[\xc2-\xdf][\x80-\xbf]'	# UTF8-2
	re+=$'|\xe0[\xa0-\xbf][\x80-\xbf]'	# UTF8-3, no overlong
	re+=$'|[\xe1-\xec\xee-\xef][\x80-\xbf]{2}'
	re+=$'|\xed[\x80-\x9f][\x80-\xbf]'	# no surrogates
	re+=$'|\xf0[\x90-\xbf][\x80-\xbf]{2}'	# UTF8-4, no overlong
	re+=$'|[\xf1-\xf3][\x80-\xbf]{3}'
	re+=$'|\xf4[\x80-\x8f][\x80-\xbf]{2}'	# max U+10FFFF
	re+=')*$'

	[[ $1 =~ $re ]]
}

_jv-json-encode-string() {
	local s=$1

	local LC_ALL=C
	local -A table=()

	# let's ensure the string is utf-8 before doing anything
	if ! _jv-validate-utf8 "$s"; then
		printf 'null'
		return 0
	fi

	# we can start at 1 because bash variables can't have nul bytes in them
	local hex byte esc i
	for ((i = 1; i < 0x20; i++)); do
		printf -v hex '%02x' "$i"

		printf -v byte '%b' "\\x$hex"
		printf -v esc '\\u%04x' "$i"
		table[$byte]=$esc
	done

	table[$'\b']='\b'
	table[$'\t']='\t'
	table[$'\n']='\n'
	table[$'\f']='\f'
	table[$'\r']='\r'

	table['\']='\\'
	table['"']='\"'

	# serialize the string
	local out=''
	local len=${#s}
	local c chunk
	for ((i = 0; i < len; i++)); do
		if (( (i % _jv_chunk_size) == 0 )); then
			chunk=${s:i:_jv_chunk_size}
		fi
		c=${chunk:i%_jv_chunk_size:1}

		esc=${table[$c]-}

		if [[ -n $esc ]]; then
			# lookup table matched for this byte
			out+=$esc
		else
			# no lookup table match, byte falls through
			out+=$c
		fi
	done


	printf '"%s"' "$out"
}

_jv-json-encode-number() {
	local num=$1
	local re='^-?([0-9]+)$'

	# don't touch the caller's BASH_REMATCH
	local BASH_REMATCH

	# make sure it walks like a duck
	if ! [[ $num =~ $re ]]; then
		printf 'null'
		return
	fi

	# make sure it quacks like a duck
	if ! printf -v num '%d' "$num"; then
		printf 'null'
		return
	fi

	printf '%s' "$num"
}

_jv-encode-variable() {
	local _jv_name=$1
	local -n _jv_ref=$_jv_name

	# before looking into the variable by name using a nameref we are going
	# to cowardly refuse to look into variables that themselves are a
	# nameref.
	# see https://github.com/bahamas10/bash-jsonvar/issues/6
	local _jv_attrs
	IFS=' ' read -r _ _jv_attrs _ < <(declare -p -- "$_jv_name")

	# declared but never set
	if [[ $_jv_attrs != *[aAn]* && ! -v _jv_ref ]]; then
		printf 'null'
		return
	fi

	case "$_jv_attrs" in
		*n*) # process namerefs
			# todo maybe warn?
			printf 'null'
			;;
		*a*) # process indexed array
			printf '['
			local _jv_value _jv_i=0
			for _jv_value in "${_jv_ref[@]}"; do
				((_jv_i++))

				# check member type
				if [[ $_jv_attrs == *i* ]]; then
					_jv-json-encode-number "$_jv_value"
				else
					_jv-json-encode-string "$_jv_value"
				fi

				if ((_jv_i < ${#_jv_ref[@]})); then
					printf ', '
				fi
			done
			printf ']'
			;;
		*A*) # process associative array
			printf '{'
			local _jv_key _jv_value _jv_sep=''
			for _jv_key in "${!_jv_ref[@]}"; do
				# keys must be strings
				if ! _jv-validate-utf8 "$_jv_key"; then
					continue
				fi

				printf '%s' "$_jv_sep"
				_jv_sep=', '

				_jv_value=${_jv_ref[$_jv_key]}

				_jv-json-encode-string "$_jv_key"
				printf ': '

				if [[ $_jv_attrs == *i* ]]; then
					_jv-json-encode-number "$_jv_value"
				else
					_jv-json-encode-string "$_jv_value"
				fi
			done
			printf '}'
			;;
		*i*) # process integer
			_jv-json-encode-number "${_jv_ref-}"
			;;
		*) # anything else, it's probably a string lol
			_jv-json-encode-string "${_jv_ref-}"
			;;
	esac

}

_jv-jsonvar() {
	local _jv_chunk_size=1024
	local _jv_all='false'
	local _jv_exported='false'
	local _jv_value='false'

	# get arguments from user
	local _jv_opts
	while [[ ${1-} == -?* ]]; do
		if [[ $1 == -- ]]; then
			shift
			break
		fi
		_jv_opts=${1#-}
		while [[ -n $_jv_opts ]]; do
			case "${_jv_opts:0:1}" in
				a) _jv_all='true';;
				e) _jv_exported='true';;
				v) _jv_value='true';;
				h) _jv-usage; return 0;;
				*)
					echo "illegal option -- ${_jv_opts:0:1}" >&2
					_jv-usage >&2
					return 2
					;;
			esac
			_jv_opts=${_jv_opts:1}
		done
		shift
	done

	local _jv_key

	# figure out what variables to look at
	local -a _jv_variables
	if $_jv_all; then
		readarray -t _jv_variables < <(compgen -v)
	elif $_jv_exported; then
		readarray -t _jv_variables < <(compgen -e)
	else
		_jv_variables=("$@")

		# ensure the user gave us *something*
		if (( ${#_jv_variables[@]} == 0 )); then
			printf '%s\n' 'variable name or flag required' >&2
			_jv-usage >&2
			return 2
		fi

		# check variables given
		local _jv_error='false'
		for _jv_key in "${_jv_variables[@]}"; do
			# warn the user if they gave us an internal name
			if [[ $_jv_key == _jv_* ]]; then
				printf '%s\n' "[error] invalid internal variable '$_jv_key'" >&2
				_jv_error='true'
			fi

			# check to make sure the variable is defined
			if ! declare -p -- "$_jv_key" &>/dev/null; then
				printf '%s\n' "[error] variable '$_jv_key' not defined" >&2
				_jv_error='true'
			fi
		done

		if $_jv_error; then
			return 1
		fi
	fi

	# loop the variables first to filter out hidden / internal var names
	local _jv_i
	local -A _jv_seen=()
	local _jv_len=${#_jv_variables[@]}
	for ((_jv_i = 0; _jv_i < _jv_len; _jv_i++)); do
		_jv_key=${_jv_variables[_jv_i]}

		# filter out internal variables by name
		if [[ $_jv_key == _jv_* ]]; then
			unset '_jv_variables[_jv_i]'
			continue
		fi

		# filter out duplicate names
		if [[ -n ${_jv_seen[$_jv_key]-} ]]; then
			unset '_jv_variables[_jv_i]'
			continue
		fi
		_jv_seen[$_jv_key]=1
	done

	# loop the remaining variables and format them
	$_jv_value || printf '{\n'
	_jv_i=0
	for _jv_key in "${_jv_variables[@]}"; do
		((_jv_i++))

		if ! $_jv_value; then
			# indent
			printf '    '

			# print the key
			_jv-json-encode-string "$_jv_key"
			printf ': '
		fi

		# print the value
		_jv-encode-variable "$_jv_key"

		# optionally print the comma
		if ! $_jv_value && ((_jv_i < ${#_jv_variables[@]})); then
			printf ','
		fi
		printf '\n'
	done
	$_jv_value || printf '}\n'
}

jsonvar() (
	shopt -u nocasematch
	set +e
	set +u
	set +o posix

	_jv-jsonvar "$@"
)

_jv-complete() {
	COMPREPLY=(
		# add all variables
		$(compgen -v -- "${COMP_WORDS[COMP_CWORD]}")

		# add the individual flags
		$(compgen -W '-a -e -v -h' -- "${COMP_WORDS[COMP_CWORD]}")
	)
}

if ( return 0 &>/dev/null ); then
	# we are being sourced
	complete -F _jv-complete jsonvar
else
	# we are being executed directly
	declare -a test_indexed=(a b c)
	declare -a test_sparse=(a b c [67]=d)
	declare -A test_assoc=([a]=1 [b]=2 [c]=3)
	declare -i test_int=67
	declare -- test_string='hello world'

	declare -ai test_indexed_ints=(0 1 2 0xff foo bar baz)
	declare -Ai test_assoc_ints=([foo]=0 [bar]=1 [baz]=0xff [bat]=foo)

	declare -a test_array_mixed_ints=(0 1 2 0xff foo bar baz)
	declare -i test_array_mixed_ints

	declare -A test_assoc_mixed_ints=([foo]=0 [bar]=1 [baz]=0xff [bat]=foo)
	declare -i test_assoc_mixed_ints

	test_bad_int='hello world'
	declare -i test_bad_int

	declare -n test_nameref='test_indexed'

	test_bad_octal='08'
	declare -i test_bad_octal

	test_big_int=99999999999999999999999
	declare -i test_big_int

	test_bad_utf8=$'a\xffb'

	jsonvar "$@"
fi
