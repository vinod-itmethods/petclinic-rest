/*
 * Copyright 2002-2017 the original author or authors.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package org.springframework.samples.petclinic.repository.jdbc;
import org.springframework.boot.sql.init.dependency.DependsOnDatabaseInitialization;
import org.springframework.context.annotation.Profile;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.PageImpl;
import org.springframework.data.domain.Pageable;
import org.springframework.jdbc.core.BeanPropertyRowMapper;
import org.springframework.jdbc.core.namedparam.BeanPropertySqlParameterSource;
import org.springframework.jdbc.core.namedparam.NamedParameterJdbcTemplate;
import org.springframework.jdbc.core.simple.SimpleJdbcInsert;
import org.springframework.orm.ObjectRetrievalFailureException;
import org.springframework.samples.petclinic.model.Owner;
import org.springframework.samples.petclinic.model.Pet;
import org.springframework.samples.petclinic.model.PetType;
import org.springframework.samples.petclinic.model.Visit;
import org.springframework.samples.petclinic.repository.OwnerRepository;
import org.springframework.samples.petclinic.util.EntityUtils;
import org.springframework.stereotype.Repository;

import javax.sql.DataSource;
import jakarta.transaction.Transactional;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * A simple JDBC-based implementation of the {@link OwnerRepository} interface.
 *
 * @author Ken Krebs
 * @author Juergen Hoeller
 * @author Rob Harrop
 * @author Sam Brannen
 * @author Thomas Risberg
 * @author Mark Fisher
 * @author Antoine Rey
 * @author Vitaliy Fedoriv
 */
@DependsOnDatabaseInitialization
@Repository
@Profile("jdbc")
public class JdbcOwnerRepositoryImpl implements OwnerRepository {

    private static final String LAST_NAME = "lastName";
    private static final List<String> OWNER_SORT_PROPERTIES = List.of(LAST_NAME, "city", "id");
    private static final String OWNER_ORDER = " ORDER BY "
        + "CASE WHEN :ascending0 THEN CASE :sort0 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END ASC, "
        + "CASE WHEN NOT :ascending0 THEN CASE :sort0 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END DESC, "
        + "CASE WHEN :sort0 = 'id' AND :ascending0 THEN id END ASC, "
        + "CASE WHEN :sort0 = 'id' AND NOT :ascending0 THEN id END DESC, "
        + "CASE WHEN :ascending1 THEN CASE :sort1 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END ASC, "
        + "CASE WHEN NOT :ascending1 THEN CASE :sort1 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END DESC, "
        + "CASE WHEN :sort1 = 'id' AND :ascending1 THEN id END ASC, "
        + "CASE WHEN :sort1 = 'id' AND NOT :ascending1 THEN id END DESC, "
        + "CASE WHEN :ascending2 THEN CASE :sort2 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END ASC, "
        + "CASE WHEN NOT :ascending2 THEN CASE :sort2 WHEN 'lastName' THEN last_name WHEN 'city' THEN city END END DESC, "
        + "CASE WHEN :sort2 = 'id' AND :ascending2 THEN id END ASC, "
        + "CASE WHEN :sort2 = 'id' AND NOT :ascending2 THEN id END DESC, id ASC LIMIT :size OFFSET :offset";

    private NamedParameterJdbcTemplate namedParameterJdbcTemplate;

    private SimpleJdbcInsert insertOwner;

    public JdbcOwnerRepositoryImpl(DataSource dataSource) {

        this.insertOwner = new SimpleJdbcInsert(dataSource)
            .withTableName("owners")
            .usingGeneratedKeyColumns("id");

        this.namedParameterJdbcTemplate = new NamedParameterJdbcTemplate(dataSource);

    }


    /**
     * Loads {@link Owner Owners} from the data store by last name, returning all owners whose last name <i>starts</i> with
     * the given name; also loads the {@link Pet Pets} and {@link Visit Visits} for the corresponding owners, if not
     * already loaded.
     */
    @Override
    public Collection<Owner> findByLastName(String lastName) throws DataAccessException {
        Map<String, Object> params = new HashMap<>();
        params.put(LAST_NAME, lastName + "%");
        List<Owner> owners = this.namedParameterJdbcTemplate.query(
            "SELECT id, first_name, last_name, address, city, telephone FROM owners WHERE last_name like :lastName",
            params,
            BeanPropertyRowMapper.newInstance(Owner.class)
        );
        loadOwnersPetsAndVisits(owners);
        return owners;
    }

    @Override
    public Page<Owner> findByLastName(String lastName, Pageable pageable) throws DataAccessException {
        Map<String, Object> params = new HashMap<>();
        params.put(LAST_NAME, lastName + "%");
        params.put("size", pageable.getPageSize());
        params.put("offset", pageable.getOffset());
        addOwnerSort(params, pageable);
        List<Owner> owners = this.namedParameterJdbcTemplate.query(
            "SELECT id, first_name, last_name, address, city, telephone FROM owners WHERE last_name like :lastName" + OWNER_ORDER,
            params,
            BeanPropertyRowMapper.newInstance(Owner.class)
        );
        loadOwnersPetsAndVisits(owners);
        Long total = this.namedParameterJdbcTemplate.queryForObject(
            "SELECT COUNT(*) FROM owners WHERE last_name like :lastName",
            params,
            Long.class
        );
        return new PageImpl<>(owners, pageable, total == null ? 0 : total);
    }

    /**
     * Loads the {@link Owner} with the supplied <code>id</code>; also loads the {@link Pet Pets} and {@link Visit Visits}
     * for the corresponding owner, if not already loaded.
     */
    @Override
    public Owner findById(int id) throws DataAccessException {
        Owner owner;
        try {
            Map<String, Object> params = new HashMap<>();
            params.put("id", id);
            owner = this.namedParameterJdbcTemplate.queryForObject(
                "SELECT id, first_name, last_name, address, city, telephone FROM owners WHERE id= :id",
                params,
                BeanPropertyRowMapper.newInstance(Owner.class)
            );
        } catch (EmptyResultDataAccessException ex) {
            throw new ObjectRetrievalFailureException(Owner.class, id);
        }
        loadPetsAndVisits(owner);
        return owner;
    }

    public void loadPetsAndVisits(final Owner owner) {
        Map<String, Object> params = new HashMap<>();
        params.put("id", owner.getId());
        final List<JdbcPet> pets = this.namedParameterJdbcTemplate.query(
            "SELECT pets.id as pets_id, name, birth_date, type_id, owner_id, visits.id as visit_id, visit_date, description, visits.pet_id as visits_pet_id FROM pets LEFT OUTER JOIN visits ON pets.id = visits.pet_id WHERE owner_id=:id ORDER BY pets.id",
            params,
            new JdbcPetVisitExtractor()
        );
        Collection<PetType> petTypes = getPetTypes();
        for (JdbcPet pet : pets) {
            pet.setType(EntityUtils.getById(petTypes, PetType.class, pet.getTypeId()));
            owner.addPet(pet);
        }
    }

    @Override
    public void save(Owner owner) throws DataAccessException {
        BeanPropertySqlParameterSource parameterSource = new BeanPropertySqlParameterSource(owner);
        if (owner.isNew()) {
            Number newKey = this.insertOwner.executeAndReturnKey(parameterSource);
            owner.setId(newKey.intValue());
        } else {
            this.namedParameterJdbcTemplate.update(
                "UPDATE owners SET first_name=:firstName, last_name=:lastName, address=:address, " +
                    "city=:city, telephone=:telephone WHERE id=:id",
                parameterSource);
        }
    }

    public Collection<PetType> getPetTypes() throws DataAccessException {
        return this.namedParameterJdbcTemplate.query(
            "SELECT id, name FROM types ORDER BY name", new HashMap<String, Object>(),
            BeanPropertyRowMapper.newInstance(PetType.class));
    }

    /**
     * Loads the {@link Pet} and {@link Visit} data for the supplied {@link List} of {@link Owner Owners}.
     *
     * @param owners the list of owners for whom the pet and visit data should be loaded
     * @see #loadPetsAndVisits(Owner)
     */
    private void loadOwnersPetsAndVisits(List<Owner> owners) {
        for (Owner owner : owners) {
            loadPetsAndVisits(owner);
        }
    }

	@Override
	public Collection<Owner> findAll() throws DataAccessException {
		List<Owner> owners = this.namedParameterJdbcTemplate.query(
	            "SELECT id, first_name, last_name, address, city, telephone FROM owners",
	            new HashMap<String, Object>(),
	            BeanPropertyRowMapper.newInstance(Owner.class));
		for (Owner owner : owners) {
            loadPetsAndVisits(owner);
        }
	    return owners;
	}

    @Override
    public Page<Owner> findAll(Pageable pageable) throws DataAccessException {
        Map<String, Object> params = new HashMap<>();
        params.put("size", pageable.getPageSize());
        params.put("offset", pageable.getOffset());
        addOwnerSort(params, pageable);
        List<Owner> owners = this.namedParameterJdbcTemplate.query(
            "SELECT id, first_name, last_name, address, city, telephone FROM owners" + OWNER_ORDER,
            params,
            BeanPropertyRowMapper.newInstance(Owner.class));
        loadOwnersPetsAndVisits(owners);
        Long total = this.namedParameterJdbcTemplate.queryForObject(
            "SELECT COUNT(*) FROM owners",
            params,
            Long.class
        );
        return new PageImpl<>(owners, pageable, total == null ? 0 : total);
    }

    private void addOwnerSort(Map<String, Object> params, Pageable pageable) {
        List<String> sortedProperties = new java.util.ArrayList<>();
        for (org.springframework.data.domain.Sort.Order order : pageable.getSort()) {
            String property = order.getProperty();
            if (!OWNER_SORT_PROPERTIES.contains(property)) {
                throw new IllegalArgumentException("Unsupported owner sort property");
            }
            // Repeated properties cannot change the ordering established by their first occurrence.
            if (!sortedProperties.contains(property)) {
                int index = sortedProperties.size();
                params.put("sort" + index, property);
                params.put("ascending" + index, order.isAscending());
                sortedProperties.add(property);
            }
        }
        for (int index = sortedProperties.size(); index < OWNER_SORT_PROPERTIES.size(); index++) {
            params.put("sort" + index, "");
            params.put("ascending" + index, true);
        }
    }

	@Override
	@Transactional
	public void delete(Owner owner) throws DataAccessException {
		Map<String, Object> ownerParams = new HashMap<>();
		ownerParams.put("id", owner.getId());
        List<Pet> pets = owner.getPets();
        // cascade delete pets
        for (Pet pet : pets){
        	Map<String, Object> petParams = new HashMap<>();
        	petParams.put("id", pet.getId());
        	// cascade delete visits
        	List<Visit> visits = pet.getVisits();
            for (Visit visit : visits){
            	Map<String, Object> visitParams = new HashMap<>();
            	visitParams.put("id", visit.getId());
            	this.namedParameterJdbcTemplate.update("DELETE FROM visits WHERE id=:id", visitParams);
            }
            this.namedParameterJdbcTemplate.update("DELETE FROM pets WHERE id=:id", petParams);
        }
        this.namedParameterJdbcTemplate.update("DELETE FROM owners WHERE id=:id", ownerParams);
	}


}
